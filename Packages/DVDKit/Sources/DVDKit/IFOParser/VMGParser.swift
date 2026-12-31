import Foundation

// MARK: - VMG Info (VIDEO_TS.IFO)

/// Parsed contents of VIDEO_TS.IFO (Video Manager).
public struct VMGInfo: Sendable, Equatable {
    /// Title search pointer table — maps global title numbers to VTS.
    public let titleSearchPointers: [TitleSearchPointer]
    /// First Play PGC — executed automatically when disc is inserted.
    public let firstPlayPGC: ProgramChain
    /// VMGM (Video Manager Menu) PGC table — root/title menus.
    public let menus: MenuTable
    /// Video attributes for VMGM menus.
    public let menuVideoAttributes: VideoAttributes
    /// Audio attributes for VMGM menus (up to 8 streams).
    public let menuAudioAttributes: [AudioAttributes]
    /// Subpicture attributes for VMGM menus (up to 32 streams).
    public let menuSubpictureAttributes: [SubpictureAttributes]
    /// Number of VTS (Video Title Sets) on the disc.
    public let numberOfVTS: UInt16
}

public enum VMGParserError: Error, Equatable {
    case invalidIdentifier(String)
    case invalidData(String)
}

/// Parses VIDEO_TS.IFO into `VMGInfo`.
public enum VMGParser {

    /// Expected file identifier at byte 0.
    private static let vmgIdentifier = "DVDVIDEO-VMG"

    public static func parse(data: Data) throws -> VMGInfo {
        var reader = IFOReader(data: data)

        // 1. Verify identifier (12 bytes at offset 0)
        let idBytes = try reader.readBytes(12)
        guard let identifier = String(data: idBytes, encoding: .ascii),
              identifier == vmgIdentifier else {
            let got = String(data: idBytes, encoding: .ascii) ?? "<non-ascii>"
            throw VMGParserError.invalidIdentifier(got)
        }

        // 2. Read header fields
        try reader.seek(to: 0x3E) // number of VTS
        let numberOfVTS = try reader.readUInt16()

        // 3. Read sector offsets from VMG header
        // Offset 0x84: byte offset to First Play PGC (FP_PGC) within VMGI
        try reader.seek(to: 0x84)
        let fpPGCByteOffset = try reader.readUInt32()

        // Offset 0xC4: sector pointer to TT_SRPT
        try reader.seek(to: 0xC4)
        let ttSrptSector = try reader.readUInt32()

        // Offset 0xC8: sector pointer to VMGM_PGCI_UT (menu PGC table)
        try reader.seek(to: 0xC8)
        let vmgmPgciUtSector = try reader.readUInt32()

        // 4. Menu video attributes at offset 0x100 (2 bytes)
        try reader.seek(to: 0x100)
        let menuVideoAttributes = try VideoAttributes(from: &reader)

        // 5. Menu audio: number of streams at 0x102, then attributes at 0x104
        try reader.seek(to: 0x102)
        let menuAudioCount = try reader.readUInt16()
        try reader.seek(to: 0x104)
        var menuAudioAttrs: [AudioAttributes] = []
        for _ in 0..<min(menuAudioCount, 8) {
            menuAudioAttrs.append(try AudioAttributes(from: &reader))
        }

        // 6. Menu subpicture: number of streams at 0x154, attributes at 0x156
        try reader.seek(to: 0x154)
        let menuSubpicCount = try reader.readUInt16()
        try reader.seek(to: 0x156)
        var menuSubpicAttrs: [SubpictureAttributes] = []
        for _ in 0..<min(menuSubpicCount, 32) {
            menuSubpicAttrs.append(try SubpictureAttributes(from: &reader))
        }

        // 7. Parse First Play PGC (byte offset within VMGI)
        let firstPlayPGC: ProgramChain
        if fpPGCByteOffset != 0 && Int(fpPGCByteOffset) < data.count {
            firstPlayPGC = try ProgramChain(from: &reader, baseOffset: Int(fpPGCByteOffset))
        } else {
            throw VMGParserError.invalidData("No First Play PGC found")
        }

        // 8. Parse Title Search Pointer Table (TT_SRPT)
        var titlePointers: [TitleSearchPointer] = []
        if ttSrptSector != 0 {
            let ttSrptOffset = Int(ttSrptSector) * 2048
            try reader.seek(to: ttSrptOffset)
            let numTitles = try reader.readUInt16()
            try reader.skip(2) // reserved
            _ = try reader.readUInt32() // end address
            for _ in 0..<numTitles {
                titlePointers.append(try TitleSearchPointer(from: &reader))
            }
        }

        // 9. Parse VMGM Menu PGC Table (PGCI_UT)
        let menus = try MenuTable.parse(from: &reader, sector: vmgmPgciUtSector, fileSize: data.count)

        return VMGInfo(
            titleSearchPointers: titlePointers,
            firstPlayPGC: firstPlayPGC,
            menus: menus,
            menuVideoAttributes: menuVideoAttributes,
            menuAudioAttributes: menuAudioAttrs,
            menuSubpictureAttributes: menuSubpicAttrs,
            numberOfVTS: numberOfVTS
        )
    }
}
