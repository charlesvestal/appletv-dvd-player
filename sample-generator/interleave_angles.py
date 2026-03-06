#!/usr/bin/env python3
"""
Multi-angle DVD VOB interleaver and IFO patcher.

Post-processes dvdauthor output to create a properly interleaved
multi-angle DVD-Video disc. dvdauthor creates sequential cells;
this tool interleaves the VOBUs and patches the IFO metadata
so the result is a spec-compliant multi-angle disc.

Usage:
    python3 interleave_angles.py <disc_dir>

    disc_dir should contain VIDEO_TS/ with dvdauthor output
    (VTS_01_0.IFO, VTS_01_1.VOB, etc.)
"""

import struct
import sys
import os
import shutil

SECTOR_SIZE = 2048

# Fixed byte offsets within a NAV pack sector (dvdauthor layout)
PCI_DATA_OFF = 0x2D   # PCI data starts after pack hdr + sys hdr + PES hdr
DSI_DATA_OFF = 0x407  # DSI data starts in second half of NAV sector

# DSI field offsets (from DSI data start)
DSI_NV_PCK_SCR  = 0x00  # 4 bytes
DSI_NV_PCK_LBN  = 0x04  # 4 bytes
DSI_VOBU_EA     = 0x08  # 4 bytes (end address relative to VOBU start)
DSI_VOBU_1STREF = 0x0C  # 4 bytes
DSI_VOBU_2NDREF = 0x10  # 4 bytes
DSI_VOBU_3RDREF = 0x14  # 4 bytes
DSI_VOBU_VOB_IDN = 0x18 # 2 bytes
DSI_VOBU_C_IDN  = 0x1B  # 1 byte (cell ID)
DSI_C_ELTM      = 0x1C  # 4 bytes (cell elapsed time)
DSI_SML_PBI     = 0x20  # 2 bytes
DSI_SML_AGLI    = 0x22  # 54 bytes (9 entries x 6 bytes)
DSI_VOBU_SRI    = 0x58  # VOBU search info (fwd/bwd pointers)

# VOBU_SRI offsets (from DSI_VOBU_SRI)
SRI_NEXT_VOBU   = 0x00  # 4 bytes
SRI_FWDA        = 0x04  # 19 x 4 bytes
SRI_NEXT_VIDEO  = 0x50  # 4 bytes
SRI_PREV_VOBU   = 0x54  # 4 bytes
SRI_BWDA        = 0x58  # 19 x 4 bytes
SRI_PREV_VIDEO  = 0xA4  # 4 bytes

# PCI field offsets (from PCI data start)
PCI_NV_PCK_LBN  = 0x00  # 4 bytes
PCI_VOBU_CAT    = 0x04  # 2 bytes
PCI_VOBU_S_PTM  = 0x08  # 4 bytes
PCI_VOBU_E_PTM  = 0x0C  # 4 bytes

# Special VOBU_SRI values
SRI_NONE = 0x3FFFFFFF
SRI_BACK_BIT = 0x80000000


def read_file(path):
    with open(path, 'rb') as f:
        return bytearray(f.read())


def write_file(path, data):
    with open(path, 'wb') as f:
        f.write(data)


def read_u8(data, off):
    return data[off]


def read_u16(data, off):
    return struct.unpack('>H', data[off:off+2])[0]


def read_u32(data, off):
    return struct.unpack('>I', data[off:off+4])[0]


def write_u8(data, off, val):
    data[off] = val & 0xFF


def write_u16(data, off, val):
    struct.pack_into('>H', data, off, val & 0xFFFF)


def write_u32(data, off, val):
    struct.pack_into('>I', data, off, val & 0xFFFFFFFF)


def is_nav_pack(sector_data):
    """Check if a sector is a NAV pack."""
    if sector_data[0:4] != b'\x00\x00\x01\xba':
        return False
    # Check for PCI: private_stream_2 with substream 0x00
    if sector_data[0x26:0x2A] != b'\x00\x00\x01\xbf':
        return False
    if sector_data[0x2C] != 0x00:  # PCI substream
        return False
    # Check for DSI: private_stream_2 with substream 0x01
    if sector_data[0x400:0x404] != b'\x00\x00\x01\xbf':
        return False
    if sector_data[0x406] != 0x01:  # DSI substream
        return False
    return True


def parse_vobus(vob_data):
    """Parse VOB into list of VOBUs with vob_id and cell_id from DSI."""
    num_sectors = len(vob_data) // SECTOR_SIZE
    vobu_list = []
    vobu_starts = []

    for s in range(num_sectors):
        sector = vob_data[s * SECTOR_SIZE:(s + 1) * SECTOR_SIZE]
        if is_nav_pack(sector):
            cell_id = sector[DSI_DATA_OFF + DSI_VOBU_C_IDN]
            vob_id = read_u16(sector, DSI_DATA_OFF + DSI_VOBU_VOB_IDN)
            vobu_starts.append((s, cell_id, vob_id))

    for i, (start, cell_id, vob_id) in enumerate(vobu_starts):
        if i + 1 < len(vobu_starts):
            end = vobu_starts[i + 1][0]
        else:
            end = num_sectors
        vobu_list.append({
            'start_sector': start,
            'num_sectors': end - start,
            'cell_id': cell_id,
            'vob_id': vob_id,
        })

    return vobu_list


def extract_vobu(vob_data, vobu):
    """Extract VOBU bytes from VOB data."""
    start = vobu['start_sector'] * SECTOR_SIZE
    end = start + vobu['num_sectors'] * SECTOR_SIZE
    return bytearray(vob_data[start:end])


def interleave_vobus(vob_data, vobu_list, num_angles):
    """
    Interleave VOBUs by angle (vob_id from DSI).
    Returns (interleaved_vob, angle_vobu_map) where angle_vobu_map[angle_idx]
    is a list of (new_sector, num_sectors) for each VOBU of that angle.
    """
    # Group VOBUs by vob_id (dvdauthor uses vob_id to distinguish angles)
    by_cell = {}
    for v in vobu_list:
        key = v['vob_id']
        if key not in by_cell:
            by_cell[key] = []
        by_cell[key].append(v)

    cell_ids = sorted(by_cell.keys())
    if len(cell_ids) != num_angles:
        print(f"  Warning: found {len(cell_ids)} angle groups, expected {num_angles}")
        num_angles = len(cell_ids)

    # Verify all angles have same number of VOBUs
    counts = [len(by_cell[cid]) for cid in cell_ids]
    min_count = min(counts)
    if len(set(counts)) > 1:
        print(f"  Warning: unequal VOBU counts per angle: {counts}")
        print(f"  Truncating to {min_count} VOBUs per angle")

    # Interleave: for each time slot, emit angle1 then angle2 then angle3
    output = bytearray()
    # Track where each angle's VOBUs end up
    angle_vobu_map = [[] for _ in range(num_angles)]

    for vobu_idx in range(min_count):
        block_start_sector = len(output) // SECTOR_SIZE
        block_vobus = []

        for angle_idx, cid in enumerate(cell_ids):
            vobu = by_cell[cid][vobu_idx]
            vobu_data = extract_vobu(vob_data, vobu)
            new_sector = len(output) // SECTOR_SIZE

            angle_vobu_map[angle_idx].append({
                'new_sector': new_sector,
                'num_sectors': vobu['num_sectors'],
                'data_offset': len(output),
                'orig_cell_id': vobu['cell_id'],
            })

            block_vobus.append({
                'angle_idx': angle_idx,
                'sector': new_sector,
                'num_sectors': vobu['num_sectors'],
            })

            output.extend(vobu_data)

        # Now patch nav packs for this interleave block
        for bv in block_vobus:
            nav_off = bv['sector'] * SECTOR_SIZE
            vobu_end = bv['num_sectors'] - 1  # relative to VOBU start

            # Patch PCI nv_pck_lbn
            write_u32(output, nav_off + PCI_DATA_OFF + PCI_NV_PCK_LBN, bv['sector'])

            # Patch DSI nv_pck_lbn
            write_u32(output, nav_off + DSI_DATA_OFF + DSI_NV_PCK_LBN, bv['sector'])

            # Patch DSI vobu_ea
            write_u32(output, nav_off + DSI_DATA_OFF + DSI_VOBU_EA, vobu_end)

            # Patch DSI vobu_vob_idn (all angles are VOB ID 1)
            write_u16(output, nav_off + DSI_DATA_OFF + DSI_VOBU_VOB_IDN, 1)

            # Patch SML_AGLI for angle 1's VOBUs (spec says only angle 1 needs it)
            # But we'll populate it for all angles for maximum compatibility
            agli_base = nav_off + DSI_DATA_OFF + DSI_SML_AGLI
            for ai in range(9):
                entry_off = agli_base + ai * 6
                if ai < num_angles:
                    # Offset from current VOBU to angle ai's VOBU in this block
                    target = block_vobus[ai]
                    offset_sectors = target['sector'] - bv['sector']
                    write_u32(output, entry_off, offset_sectors & 0xFFFFFFFF)
                    write_u16(output, entry_off + 4, target['num_sectors'])
                else:
                    write_u32(output, entry_off, 0)
                    write_u16(output, entry_off + 4, 0)

    # Second pass: patch VOBU_SRI forward/backward pointers for each angle
    for angle_idx in range(num_angles):
        vobus = angle_vobu_map[angle_idx]
        for i, v in enumerate(vobus):
            nav_off = v['new_sector'] * SECTOR_SIZE
            sri_base = nav_off + DSI_DATA_OFF + DSI_VOBU_SRI

            # Next VOBU of same angle
            if i + 1 < len(vobus):
                next_off = vobus[i + 1]['new_sector'] - v['new_sector']
                write_u32(output, sri_base + SRI_NEXT_VOBU, next_off)
                write_u32(output, sri_base + SRI_NEXT_VIDEO, next_off)
            else:
                write_u32(output, sri_base + SRI_NEXT_VOBU, SRI_NONE)
                write_u32(output, sri_base + SRI_NEXT_VIDEO, SRI_NONE)

            # Previous VOBU of same angle
            if i > 0:
                prev_off = v['new_sector'] - vobus[i - 1]['new_sector']
                write_u32(output, sri_base + SRI_PREV_VOBU, SRI_BACK_BIT | prev_off)
                write_u32(output, sri_base + SRI_PREV_VIDEO, SRI_BACK_BIT | prev_off)
            else:
                write_u32(output, sri_base + SRI_PREV_VOBU, SRI_NONE)
                write_u32(output, sri_base + SRI_PREV_VIDEO, SRI_NONE)

            # Zero out forward/backward search arrays (not essential for basic playback)
            for j in range(19):
                write_u32(output, sri_base + SRI_FWDA + j * 4, SRI_NONE)
                write_u32(output, sri_base + SRI_BWDA + j * 4, SRI_NONE)

    return output, angle_vobu_map


def patch_ifo(ifo_data, angle_vobu_map, num_angles):
    """Patch VTS IFO for multi-angle playback."""
    # Find PGCI table
    # VTS_PGCIT sector is at IFO header offset 0xCC (4 bytes)
    pgcit_sector = read_u32(ifo_data, 0xCC)
    pgcit_off = pgcit_sector * SECTOR_SIZE

    # Number of PGCs
    nr_pgcs = read_u16(ifo_data, pgcit_off)

    # First PGC offset (from PGCIT start)
    # Search pointer at pgcit + 8: category(4) + offset(4)
    pgc_rel_off = read_u32(ifo_data, pgcit_off + 8 + 4)
    pgc_off = pgcit_off + pgc_rel_off

    print(f"  PGCIT at sector {pgcit_sector} (0x{pgcit_off:X})")
    print(f"  PGC at 0x{pgc_off:X}")

    nr_programs = read_u8(ifo_data, pgc_off + 2)
    nr_cells = read_u8(ifo_data, pgc_off + 3)
    print(f"  Original: {nr_programs} programs, {nr_cells} cells")

    if nr_cells != num_angles:
        print(f"  ERROR: expected {num_angles} cells, got {nr_cells}")
        return ifo_data

    # Change nr_of_programs to 1 (all cells are angle variants of 1 program)
    write_u8(ifo_data, pgc_off + 2, 1)

    # Update program map: first entry should be cell 1 (it already is)
    pgm_map_off = pgc_off + read_u16(ifo_data, pgc_off + 0xE6)
    write_u8(ifo_data, pgm_map_off, 1)  # program 1 → cell 1

    # Get cell playback table offset
    cb_off = pgc_off + read_u16(ifo_data, pgc_off + 0xE8)
    cp_off = pgc_off + read_u16(ifo_data, pgc_off + 0xEA)

    # Total sector range of the interleaved VOB
    all_sectors = []
    for angle_idx in range(num_angles):
        for v in angle_vobu_map[angle_idx]:
            all_sectors.append(v['new_sector'])
            all_sectors.append(v['new_sector'] + v['num_sectors'] - 1)
    first_sector = min(all_sectors)
    last_sector = max(all_sectors)

    # Patch cell playback entries (24 bytes each)
    for cell_idx in range(num_angles):
        entry_off = cb_off + cell_idx * 24

        # Cell type flags (byte 0)
        if cell_idx == 0:
            block_mode = 0b01  # first cell of angle block
        elif cell_idx == num_angles - 1:
            block_mode = 0b11  # last cell of angle block
        else:
            block_mode = 0b10  # middle cell of angle block

        block_type = 0b01     # angle block
        seamless_play = 1
        interleaved = 1
        stc_disc = 0
        seamless_angle = 1

        cell_flags = ((block_mode << 6) | (block_type << 4) |
                      (seamless_play << 3) | (interleaved << 2) |
                      (stc_disc << 1) | seamless_angle)
        write_u8(ifo_data, entry_off, cell_flags)

        # Byte 1: playback mode + restricted (leave as 0)
        write_u8(ifo_data, entry_off + 1, 0)

        # Bytes 4-7: playback_time (keep original from dvdauthor)

        # Bytes 8-11: first_sector (all angles span the full interleaved block)
        write_u32(ifo_data, entry_off + 8, first_sector)

        # Bytes 12-15: first_ILVU_end_sector
        # End sector of the first ILVU for this angle
        if angle_vobu_map[cell_idx]:
            first_vobu = angle_vobu_map[cell_idx][0]
            ilvu_end = first_vobu['new_sector'] + first_vobu['num_sectors'] - 1
            write_u32(ifo_data, entry_off + 12, ilvu_end)
        else:
            write_u32(ifo_data, entry_off + 12, first_sector)

        # Bytes 16-19: last_VOBU_start_sector
        if angle_vobu_map[cell_idx]:
            last_vobu = angle_vobu_map[cell_idx][-1]
            write_u32(ifo_data, entry_off + 16, last_vobu['new_sector'])
        else:
            write_u32(ifo_data, entry_off + 16, first_sector)

        # Bytes 20-23: last_sector
        write_u32(ifo_data, entry_off + 20, last_sector)

        angle_name = ["first", "middle", "last"][min(cell_idx, 2) if num_angles > 2
                                                   else [0, 2][cell_idx]]
        if num_angles == 2:
            angle_name = ["first", "last"][cell_idx]
        print(f"  Cell {cell_idx+1}: angle block ({['first','middle','last'][block_mode-1]}), "
              f"flags=0x{cell_flags:02X}, sectors {first_sector}-{last_sector}")

    # Patch cell position entries (4 bytes each)
    # All cells should be VOB ID 1 (single interleaved VOB)
    for cell_idx in range(num_angles):
        entry_off = cp_off + cell_idx * 4
        write_u16(ifo_data, entry_off, 1)        # vob_id_nr = 1
        write_u8(ifo_data, entry_off + 2, 0)     # reserved
        write_u8(ifo_data, entry_off + 3, cell_idx + 1)  # cell_id_nr

    # Update VTS_C_ADT (Cell Address Table)
    # Located at sector specified in VTS_MAT offset 0xE0
    c_adt_sector = read_u32(ifo_data, 0xE0)
    if c_adt_sector > 0:
        c_adt_off = c_adt_sector * SECTOR_SIZE
        nr_entries = read_u16(ifo_data, c_adt_off)
        last_byte = read_u32(ifo_data, c_adt_off + 4)
        print(f"  C_ADT at sector {c_adt_sector}: {nr_entries} entries")

        # Each C_ADT entry: vob_idn(2) + cell_idn(1) + pad(1) + start_sector(4) + last_sector(4) = 12 bytes
        # Header is 8 bytes (nr_of_vob(2) + reserved(2) + last_byte(4))
        for i in range(min(nr_entries, num_angles)):
            entry_off = c_adt_off + 8 + i * 12
            write_u16(ifo_data, entry_off, 1)      # vob_idn = 1
            write_u8(ifo_data, entry_off + 2, i + 1)  # cell_idn
            write_u8(ifo_data, entry_off + 3, 0)   # padding
            write_u32(ifo_data, entry_off + 4, first_sector)
            write_u32(ifo_data, entry_off + 8, last_sector)

    # Update VTS_VOBU_ADMAP (VOBU Address Map)
    # Located at sector specified in VTS_MAT offset 0xE4
    vobu_admap_sector = read_u32(ifo_data, 0xE4)
    if vobu_admap_sector > 0:
        admap_off = vobu_admap_sector * SECTOR_SIZE
        # VOBU_ADMAP: last_byte(4) then array of sector addresses (4 bytes each)
        # We need to list ALL VOBUs in sector order
        all_vobus = []
        for angle_idx in range(num_angles):
            for v in angle_vobu_map[angle_idx]:
                all_vobus.append(v['new_sector'])
        all_vobus.sort()

        # Write new VOBU address map
        last_byte = len(all_vobus) * 4 - 1
        write_u32(ifo_data, admap_off, last_byte)
        for i, sector in enumerate(all_vobus):
            write_u32(ifo_data, admap_off + 4 + i * 4, sector)
        print(f"  VOBU_ADMAP: {len(all_vobus)} entries written")

    # Update VTS_TMAPT if present (can skip for test disc)

    return ifo_data


def main():
    if len(sys.argv) != 2:
        print(f"Usage: {sys.argv[0]} <disc_dir>")
        print(f"  disc_dir should contain VIDEO_TS/ with dvdauthor output")
        sys.exit(1)

    disc_dir = sys.argv[1]
    vts_dir = os.path.join(disc_dir, 'VIDEO_TS')

    vob_path = os.path.join(vts_dir, 'VTS_01_1.VOB')
    ifo_path = os.path.join(vts_dir, 'VTS_01_0.IFO')
    bup_path = os.path.join(vts_dir, 'VTS_01_0.BUP')

    if not os.path.exists(vob_path):
        print(f"Error: {vob_path} not found")
        sys.exit(1)

    print("  Reading VOB...")
    vob_data = read_file(vob_path)

    print("  Parsing VOBUs...")
    vobu_list = parse_vobus(vob_data)
    print(f"  Found {len(vobu_list)} VOBUs")

    # Identify angles by vob_id (dvdauthor distinguishes angles by vob_id)
    vob_ids = sorted(set(v['vob_id'] for v in vobu_list))
    num_angles = len(vob_ids)
    print(f"  Detected {num_angles} angles (vob IDs: {vob_ids})")

    for vid in vob_ids:
        count = sum(1 for v in vobu_list if v['vob_id'] == vid)
        sectors = sum(v['num_sectors'] for v in vobu_list if v['vob_id'] == vid)
        print(f"    VOB {vid}: {count} VOBUs, {sectors} sectors")

    if num_angles < 2:
        print("  Error: need at least 2 angles to interleave")
        sys.exit(1)

    print("  Interleaving VOBUs...")
    interleaved_vob, angle_vobu_map = interleave_vobus(vob_data, vobu_list, num_angles)
    print(f"  Interleaved VOB: {len(interleaved_vob)} bytes ({len(interleaved_vob) // SECTOR_SIZE} sectors)")

    print("  Writing interleaved VOB...")
    write_file(vob_path, interleaved_vob)

    print("  Patching VTS IFO...")
    ifo_data = read_file(ifo_path)
    ifo_data = patch_ifo(ifo_data, angle_vobu_map, num_angles)
    write_file(ifo_path, ifo_data)

    # BUP must match IFO
    print("  Updating VTS BUP...")
    write_file(bup_path, ifo_data)

    # Patch VMG TT_SRPT numberOfAngles for the first title
    vmg_ifo_path = os.path.join(vts_dir, 'VIDEO_TS.IFO')
    vmg_bup_path = os.path.join(vts_dir, 'VIDEO_TS.BUP')
    if os.path.exists(vmg_ifo_path):
        print("  Patching VMG TT_SRPT numberOfAngles...")
        vmg_data = read_file(vmg_ifo_path)
        tt_srpt_sector = read_u32(vmg_data, 0xC4)
        if tt_srpt_sector > 0:
            tt_srpt_off = tt_srpt_sector * SECTOR_SIZE
            nr_titles = read_u16(vmg_data, tt_srpt_off)
            # Patch numberOfAngles for each title entry (12 bytes each, starting at offset 8)
            # numberOfAngles is at byte 1 of each entry
            for t in range(nr_titles):
                entry_off = tt_srpt_off + 8 + t * 12
                write_u8(vmg_data, entry_off + 1, num_angles)
            write_file(vmg_ifo_path, vmg_data)
            if os.path.exists(vmg_bup_path):
                write_file(vmg_bup_path, vmg_data)
            print(f"  VMG: set numberOfAngles={num_angles} for {nr_titles} title(s)")

    print("  Multi-angle interleaving complete!")
    print(f"    Angles: {num_angles}")
    for ai in range(num_angles):
        vobus = angle_vobu_map[ai]
        print(f"    Angle {ai+1}: {len(vobus)} VOBUs, "
              f"sectors {vobus[0]['new_sector']}-{vobus[-1]['new_sector'] + vobus[-1]['num_sectors'] - 1}")


if __name__ == '__main__':
    main()
