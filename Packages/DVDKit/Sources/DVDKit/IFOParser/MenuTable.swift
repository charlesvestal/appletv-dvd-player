import Foundation

/// The menu PGCs for one language.
public struct MenuTable: Sendable, Equatable {
    public let pgcs: [ProgramChain]
    /// Entry code of each PGC. Bit 7 marks an entry point; bits 3-0 are the menu ID.
    public let entryCodes: [UInt8]

    public init(pgcs: [ProgramChain] = [], entryCodes: [UInt8] = []) {
        self.pgcs = pgcs
        self.entryCodes = entryCodes
    }

    /// Index of the PGC for a menu ID: 2 title, 3 root, 4 subpicture, 5 audio, 6 angle, 7 chapter.
    public func index(ofMenu id: Int) -> Int? {
        entryCodes.firstIndex { $0 & 0x80 != 0 && Int($0 & 0x0F) == id }
    }

    /// Read the PGCI_UT table at a sector of an IFO file. Uses the preferred language
    /// if the disc has it, and the first language otherwise.
    static func parse(from reader: inout IFOReader, sector: UInt32, fileSize: Int,
                      language: UInt16 = 0x656E) throws -> MenuTable {
        guard sector != 0 else { return MenuTable() }
        let table = Int(sector) * 2048
        try reader.seek(to: table)
        let unitCount = try reader.readUInt16()
        try reader.skip(6) // reserved, end address

        var units: [(language: UInt16, offset: UInt32)] = []
        for _ in 0..<unitCount {
            let code = try reader.readUInt16()
            try reader.skip(2) // language extension, menus present
            units.append((code, try reader.readUInt32()))
        }
        guard let unit = units.first(where: { $0.language == language }) ?? units.first else { return MenuTable() }

        let base = table + Int(unit.offset)
        try reader.seek(to: base)
        let count = try reader.readUInt16()
        try reader.skip(6) // reserved, end address
        var entries: [(code: UInt8, offset: UInt32)] = []
        for _ in 0..<count {
            let code = try reader.readUInt8()
            try reader.skip(3) // block info, parental mask
            entries.append((code, try reader.readUInt32()))
        }
        entries = entries.filter { base + Int($0.offset) < fileSize }
        return MenuTable(
            pgcs: try entries.map { try ProgramChain(from: &reader, baseOffset: base + Int($0.offset)) },
            entryCodes: entries.map(\.code))
    }
}
