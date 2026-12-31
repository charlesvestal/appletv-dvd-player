import Foundation

// MARK: - VTS Info (VTS_xx_0.IFO)

/// Parsed contents of a single VTS (Video Title Set) IFO file.
public struct VTSInfo: Sendable, Equatable {
    /// VTS number (1-based, derived from filename).
    public let vtsNumber: Int
    /// PGC info table — all PGCs for titles in this VTS.
    public let pgcInfoTable: [ProgramChain]
    /// Part-of-title search pointer table — maps (VTS title, chapter) → (PGC, program).
    public let partOfTitleSearchTable: [[PartOfTitle]]
    /// Cell address table.
    public let cellAddressTable: [CellAddress]
    /// VTSM (VTS Menu) PGCs.
    public let menus: MenuTable
    /// Video attributes for the title content.
    public let videoAttributes: VideoAttributes
    /// Audio attributes (up to 8 streams).
    public let audioAttributes: [AudioAttributes]
    /// Audio attributes of the menus in this title set.
    public let menuAudioAttributes: [AudioAttributes]
    public let menuVideoAttributes: VideoAttributes
    /// Subpicture attributes (up to 32 streams).
    public let subpictureAttributes: [SubpictureAttributes]
}

public enum VTSParserError: Error, Equatable {
    case invalidIdentifier(String)
    case invalidData(String)
}

/// Parses VTS_xx_0.IFO into `VTSInfo`.
public enum VTSParser {

    private static let vtsIdentifier = "DVDVIDEO-VTS"

    public static func parse(data: Data, vtsNumber: Int) throws -> VTSInfo {
        var reader = IFOReader(data: data)

        // 1. Verify identifier (12 bytes at offset 0)
        let idBytes = try reader.readBytes(12)
        guard let identifier = String(data: idBytes, encoding: .ascii),
              identifier == vtsIdentifier else {
            let got = String(data: idBytes, encoding: .ascii) ?? "<non-ascii>"
            throw VTSParserError.invalidIdentifier(got)
        }

        // 2. Sector offsets from VTS header
        // 0xC0: VTSM_VOBS, 0xC4: VTSTT_VOBS (skip both)
        // 0xC8: VTS_PTT_SRPT sector
        try reader.seek(to: 0xC8)
        let pttSrptSector = try reader.readUInt32()

        // 0xCC: VTS_PGCIT sector
        let pgcitSector = try reader.readUInt32()

        // 0xD0: VTSM_PGCI_UT sector (menu PGC table)
        let vtsmPgciUtSector = try reader.readUInt32()

        // 0xE0: VTS_C_ADT sector (cell address table)
        try reader.seek(to: 0xE0)
        let cellAdtSector = try reader.readUInt32()

        // Menu video attributes at 0x100
        try reader.seek(to: 0x100)
        let menuVideoAttributes = try VideoAttributes(from: &reader)

        // Menu audio: count at 0x102, attributes at 0x104
        try reader.seek(to: 0x102)
        let menuAudioCount = try reader.readUInt16()
        try reader.seek(to: 0x104)
        var menuAudioAttrs: [AudioAttributes] = []
        for _ in 0..<min(menuAudioCount, 8) {
            menuAudioAttrs.append(try AudioAttributes(from: &reader))
        }

        // 3. Video attributes at 0x200 (2 bytes)
        try reader.seek(to: 0x200)
        let videoAttributes = try VideoAttributes(from: &reader)

        // 4. Audio: count at 0x202, attributes at 0x204
        try reader.seek(to: 0x202)
        let audioCount = try reader.readUInt16()
        try reader.seek(to: 0x204)
        var audioAttrs: [AudioAttributes] = []
        for _ in 0..<min(audioCount, 8) {
            audioAttrs.append(try AudioAttributes(from: &reader))
        }

        // 5. Subpicture: count at 0x254, attributes at 0x256
        try reader.seek(to: 0x254)
        let subpicCount = try reader.readUInt16()
        try reader.seek(to: 0x256)
        var subpicAttrs: [SubpictureAttributes] = []
        for _ in 0..<min(subpicCount, 32) {
            subpicAttrs.append(try SubpictureAttributes(from: &reader))
        }

        // 6. Parse VTS_PGCIT (PGC Info Table)
        var pgcs: [ProgramChain] = []
        if pgcitSector != 0 {
            let pgcitOffset = Int(pgcitSector) * 2048
            try reader.seek(to: pgcitOffset)
            let numPGCs = try reader.readUInt16()
            try reader.skip(2) // reserved
            _ = try reader.readUInt32() // end address

            // Each entry: 4 bytes PGC category + 4 bytes offset from pgcitOffset
            var pgcOffsets: [UInt32] = []
            for _ in 0..<numPGCs {
                try reader.skip(4) // PGC category
                let offset = try reader.readUInt32()
                pgcOffsets.append(offset)
            }

            for offset in pgcOffsets {
                let pgcBase = pgcitOffset + Int(offset)
                if pgcBase < data.count {
                    pgcs.append(try ProgramChain(from: &reader, baseOffset: pgcBase))
                }
            }
        }

        // 7. Parse VTS_PTT_SRPT (Part-of-Title Search Pointer Table)
        var pttTable: [[PartOfTitle]] = []
        if pttSrptSector != 0 {
            let pttOffset = Int(pttSrptSector) * 2048
            try reader.seek(to: pttOffset)
            let numTitles = try reader.readUInt16()
            try reader.skip(2) // reserved
            let pttEndAddress = try reader.readUInt32() // last byte offset relative to pttOffset
            let pttEndByte = pttOffset + Int(pttEndAddress) + 1

            // Read per-title offsets (each 4 bytes, relative to pttOffset)
            var titleOffsets: [UInt32] = []
            for _ in 0..<numTitles {
                titleOffsets.append(try reader.readUInt32())
            }

            // Parse each title's PTT entries
            for i in 0..<Int(numTitles) {
                let titleBase = pttOffset + Int(titleOffsets[i])
                let nextBoundary: Int
                if i + 1 < Int(numTitles) {
                    nextBoundary = pttOffset + Int(titleOffsets[i + 1])
                } else {
                    nextBoundary = pttEndByte
                }
                let entryCount = max(0, (nextBoundary - titleBase) / 4)

                try reader.seek(to: titleBase)
                var parts: [PartOfTitle] = []
                for _ in 0..<entryCount {
                    parts.append(try PartOfTitle(from: &reader))
                }
                pttTable.append(parts)
            }
        }

        // 8. Parse Cell Address Table
        var cellAddresses: [CellAddress] = []
        if cellAdtSector != 0 {
            let cadtOffset = Int(cellAdtSector) * 2048
            try reader.seek(to: cadtOffset)
            let numEntries = try reader.readUInt16()
            try reader.skip(2) // reserved
            _ = try reader.readUInt32() // end address

            for _ in 0..<numEntries {
                cellAddresses.append(try CellAddress(from: &reader))
            }
        }

        // 9. Parse VTSM Menu PGCs
        let menus = try MenuTable.parse(from: &reader, sector: vtsmPgciUtSector, fileSize: data.count)

        return VTSInfo(
            vtsNumber: vtsNumber,
            pgcInfoTable: pgcs,
            partOfTitleSearchTable: pttTable,
            cellAddressTable: cellAddresses,
            menus: menus,
            videoAttributes: videoAttributes,
            audioAttributes: audioAttrs,
            menuAudioAttributes: menuAudioAttrs,
            menuVideoAttributes: menuVideoAttributes,
            subpictureAttributes: subpicAttrs
        )
    }
}
