import Testing
@testable import DVDKit
import Foundation

@Suite("VTSParser Tests")
struct VTSParserTests {

    /// Build a minimal valid VTS IFO with one PGC containing two cells.
    private func buildMinimalVTS() -> Data {
        // Layout:
        // Sector 0: VTS header
        // Sector 1: VTS_PGCIT (PGC info table)
        // Sector 2: VTS_PTT_SRPT (part-of-title search)
        // Sector 3: Cell Address Table

        var data = Data(repeating: 0, count: 2048 * 5)

        // Identifier
        let id = "DVDVIDEO-VTS".data(using: .ascii)!
        data.replaceSubrange(0..<12, with: id)

        // Sector offsets in VTS header:
        // 0xC8: VTS_PTT_SRPT sector = 2
        writeUInt32(&data, offset: 0xC8, value: 2)
        // 0xCC: VTS_PGCIT sector = 1
        writeUInt32(&data, offset: 0xCC, value: 1)
        // 0xD0: VTSM_PGCI_UT = 0 (no menus)
        writeUInt32(&data, offset: 0xD0, value: 0)
        // 0xE0: VTS_C_ADT = 3
        writeUInt32(&data, offset: 0xE0, value: 3)

        // Video attributes at 0x200: MPEG2, NTSC, 16:9
        data[0x200] = 0x4C
        data[0x201] = 0x00

        // Audio count = 1 at 0x202
        writeUInt16(&data, offset: 0x202, value: 1)
        // Audio attributes at 0x204 (8 bytes)
        data[0x204] = 0x00  // AC3
        data[0x205] = 0x01  // 48kHz, 2 channels (1+1)
        data[0x206] = 0x65  // 'e'
        data[0x207] = 0x6E  // 'n'
        // skip 4 more bytes (already zero)

        // Subpicture count = 0 at 0x254
        writeUInt16(&data, offset: 0x254, value: 0)

        // --- Sector 1: VTS_PGCIT ---
        let pgcitBase = 2048
        // numPGCs = 1
        writeUInt16(&data, offset: pgcitBase, value: 1)
        // reserved + end address
        writeUInt16(&data, offset: pgcitBase + 2, value: 0)
        writeUInt32(&data, offset: pgcitBase + 4, value: 0) // end address (not critical for test)

        // PGC entry: 4 bytes category + 4 bytes offset
        writeUInt32(&data, offset: pgcitBase + 8, value: 0) // category
        writeUInt32(&data, offset: pgcitBase + 12, value: 16) // PGC offset from pgcitBase

        // PGC at pgcitBase + 16
        let pgcBase = pgcitBase + 16
        // Minimal PGC with 2 programs, 2 cells, no commands
        // PGC layout (DVD spec): 0xEC (236) byte header
        //   0x02: nr_of_programs, 0x03: nr_of_cells
        //   0x04: playback_time (4 bytes)
        //   0xE4: command_tbl_offset, 0xE6: program_map_offset
        //   0xE8: cell_playback_offset, 0xEA: cell_position_offset
        data[pgcBase + 0x02] = 0x02  // 2 programs
        data[pgcBase + 0x03] = 0x02  // 2 cells

        // Playback time at PGC + 0x04: 00:01:30:00 @ 30fps
        data[pgcBase + 0x04] = 0x00  // hours BCD
        data[pgcBase + 0x05] = 0x01  // minutes BCD
        data[pgcBase + 0x06] = 0x30  // seconds BCD
        data[pgcBase + 0x07] = 0xC0  // 0 frames, 30fps

        // Table offsets (relative to PGC start)
        let pgcHeaderEnd: UInt16 = 0xEC // 236
        let programMapRelOffset = pgcHeaderEnd        // program map right after header
        let cellPlaybackRelOffset = programMapRelOffset + 2  // 2 program map bytes
        writeUInt16(&data, offset: pgcBase + 0xE4, value: 0) // no command table
        writeUInt16(&data, offset: pgcBase + 0xE6, value: programMapRelOffset)
        writeUInt16(&data, offset: pgcBase + 0xE8, value: cellPlaybackRelOffset)
        writeUInt16(&data, offset: pgcBase + 0xEA, value: 0) // no cell position

        // Program map at PGC + 0xEC: 2 entries
        data[pgcBase + Int(programMapRelOffset)] = 0x01  // program 1 starts at cell 1
        data[pgcBase + Int(programMapRelOffset) + 1] = 0x02  // program 2 starts at cell 2

        // Cell playback at PGC + 0xEE: 2 cells, each 24 bytes
        writeCellPlayback(&data, offset: pgcBase + Int(cellPlaybackRelOffset),
                          startSector: 0x1000, endSector: 0x1FFF)
        writeCellPlayback(&data, offset: pgcBase + Int(cellPlaybackRelOffset) + 24,
                          startSector: 0x2000, endSector: 0x2FFF)

        // --- Sector 2: VTS_PTT_SRPT ---
        let pttBase = 2048 * 2
        // numTitles = 1
        writeUInt16(&data, offset: pttBase, value: 1)
        writeUInt16(&data, offset: pttBase + 2, value: 0) // reserved
        // end address = last byte offset relative to pttBase
        // Data: header(8) + 1 title offset(4) + 2 PTT entries(8) = 20, last byte = 19
        writeUInt32(&data, offset: pttBase + 4, value: 19)

        // Title 1 offset (relative to pttBase) = 12 (after header + 1 offset entry)
        writeUInt32(&data, offset: pttBase + 8, value: 12)

        // PTT entries at pttBase + 12: 2 chapters
        // Chapter 1: PGC 1, program 1
        writeUInt16(&data, offset: pttBase + 12, value: 1)
        writeUInt16(&data, offset: pttBase + 14, value: 1)
        // Chapter 2: PGC 1, program 2
        writeUInt16(&data, offset: pttBase + 16, value: 1)
        writeUInt16(&data, offset: pttBase + 18, value: 2)

        // --- Sector 3: VTS_C_ADT ---
        let cadtBase = 2048 * 3
        // numEntries = 2
        writeUInt16(&data, offset: cadtBase, value: 2)
        writeUInt16(&data, offset: cadtBase + 2, value: 0) // reserved
        writeUInt32(&data, offset: cadtBase + 4, value: 0) // end address

        // Cell 1
        writeCellAddress(&data, offset: cadtBase + 8,
                         vobID: 1, cellID: 1, startSector: 0x1000, lastSector: 0x1FFF)
        // Cell 2
        writeCellAddress(&data, offset: cadtBase + 20,
                         vobID: 1, cellID: 2, startSector: 0x2000, lastSector: 0x2FFF)

        return data
    }

    @Test("VTS identifier check rejects invalid")
    func rejectsInvalidIdentifier() {
        let data = Data(repeating: 0, count: 2048)
        #expect(throws: VTSParserError.self) {
            try VTSParser.parse(data: data, vtsNumber: 1)
        }
    }

    @Test("Minimal VTS parses successfully")
    func parsesMinimalVTS() throws {
        let data = buildMinimalVTS()
        let vts = try VTSParser.parse(data: data, vtsNumber: 1)

        #expect(vts.vtsNumber == 1)
        #expect(vts.pgcInfoTable.count == 1)
        #expect(vts.pgcInfoTable[0].cellPlaybackTable.count == 2)
        #expect(vts.pgcInfoTable[0].programMap.count == 2)
    }

    @Test("VTS video attributes parse")
    func videoAttributes() throws {
        let data = buildMinimalVTS()
        let vts = try VTSParser.parse(data: data, vtsNumber: 1)

        #expect(vts.videoAttributes.codingMode == .mpeg2)
        #expect(vts.videoAttributes.standard == .ntsc)
        #expect(vts.videoAttributes.aspectRatio == .sixteenByNine)
    }

    @Test("VTS audio attributes parse")
    func audioAttributes() throws {
        let data = buildMinimalVTS()
        let vts = try VTSParser.parse(data: data, vtsNumber: 1)

        #expect(vts.audioAttributes.count == 1)
        #expect(vts.audioAttributes[0].codingMode == .ac3)
        #expect(vts.audioAttributes[0].languageCode == "en")
    }

    @Test("VTS part-of-title search table")
    func partOfTitleSearch() throws {
        let data = buildMinimalVTS()
        let vts = try VTSParser.parse(data: data, vtsNumber: 1)

        #expect(vts.partOfTitleSearchTable.count == 1)
        #expect(vts.partOfTitleSearchTable[0].count == 2)
        #expect(vts.partOfTitleSearchTable[0][0].pgcNumber == 1)
        #expect(vts.partOfTitleSearchTable[0][0].programNumber == 1)
        #expect(vts.partOfTitleSearchTable[0][1].programNumber == 2)
    }

    @Test("VTS cell address table")
    func cellAddressTable() throws {
        let data = buildMinimalVTS()
        let vts = try VTSParser.parse(data: data, vtsNumber: 1)

        #expect(vts.cellAddressTable.count == 2)
        #expect(vts.cellAddressTable[0].vobID == 1)
        #expect(vts.cellAddressTable[0].startSector == 0x1000)
        #expect(vts.cellAddressTable[1].cellID == 2)
        #expect(vts.cellAddressTable[1].lastSector == 0x2FFF)
    }

    @Test("Cell playback sectors are correct")
    func cellPlaybackSectors() throws {
        let data = buildMinimalVTS()
        let vts = try VTSParser.parse(data: data, vtsNumber: 1)
        let cells = vts.pgcInfoTable[0].cellPlaybackTable

        #expect(cells[0].firstVOBUStartSector == 0x1000)
        #expect(cells[0].lastVOBUEndSector == 0x1FFF)
        #expect(cells[1].firstVOBUStartSector == 0x2000)
        #expect(cells[1].lastVOBUEndSector == 0x2FFF)
    }

    // MARK: - Helpers

    private func writeUInt16(_ data: inout Data, offset: Int, value: UInt16) {
        data[offset] = UInt8((value >> 8) & 0xFF)
        data[offset + 1] = UInt8(value & 0xFF)
    }

    private func writeUInt32(_ data: inout Data, offset: Int, value: UInt32) {
        data[offset] = UInt8((value >> 24) & 0xFF)
        data[offset + 1] = UInt8((value >> 16) & 0xFF)
        data[offset + 2] = UInt8((value >> 8) & 0xFF)
        data[offset + 3] = UInt8(value & 0xFF)
    }

    private func writeCellPlayback(_ data: inout Data, offset: Int,
                                    startSector: UInt32, endSector: UInt32) {
        // 24 bytes: flags(2) + reserved(2) + DVDTime(4) + 4 sector fields (4*4=16)
        // flags = 0 (normal cell, not in block)
        // DVDTime = zeros
        // Sectors:
        writeUInt32(&data, offset: offset + 8, value: startSector)  // firstVOBUStartSector
        writeUInt32(&data, offset: offset + 12, value: 0)           // firstILVUEndSector
        writeUInt32(&data, offset: offset + 16, value: endSector)   // lastVOBUStartSector
        writeUInt32(&data, offset: offset + 20, value: endSector)   // lastVOBUEndSector
    }

    private func writeCellAddress(_ data: inout Data, offset: Int,
                                   vobID: UInt16, cellID: UInt8,
                                   startSector: UInt32, lastSector: UInt32) {
        // 12 bytes: vobID(2) + cellID(1) + pad(1) + startSector(4) + lastSector(4)
        writeUInt16(&data, offset: offset, value: vobID)
        data[offset + 2] = cellID
        data[offset + 3] = 0 // padding
        writeUInt32(&data, offset: offset + 4, value: startSector)
        writeUInt32(&data, offset: offset + 8, value: lastSector)
    }
}
