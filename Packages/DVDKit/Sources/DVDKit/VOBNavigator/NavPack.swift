import Foundation

/// A menu button.
public struct DVDButton: Sendable, Equatable {
    /// Position in video pixels.
    public var xStart = 0, yStart = 0, xEnd = 0, yEnd = 0
    /// Index into `ButtonHighlights.colors`, or nil if the button has no highlight.
    public var colorGroup: Int?
    /// Activate the button as soon as it is highlighted.
    public var activatesOnSelect = false
    /// Buttons reached with the arrow keys, starting at 1. 0 means none.
    public var up = 0, down = 0, left = 0, right = 0
    public var command: DVDCommand

    public init(command: DVDCommand) { self.command = command }
}

/// Highlight colors for a button. Each holds four palette indexes (bits 31-16)
/// and four contrast values (bits 15-0), for pixel values 3, 2, 1, 0.
public struct HighlightColors: Sendable, Equatable {
    public let selected: UInt32
    public let activated: UInt32
}

/// The buttons that apply to one VOBU.
public struct ButtonHighlights: Sendable, Equatable {
    public var buttons: [DVDButton]
    public var colors: [HighlightColors] = []
    /// True if this menu differs from the one in the previous VOBU.
    public var isNew = true
    /// Button to select when the menu appears, or 0.
    public var forcedSelect = 0
    /// Button to activate when the menu ends, or 0.
    public var forcedActivate = 0
    /// 90 kHz times between which the buttons can be selected.
    public var startPTS: UInt32 = 0, endPTS: UInt32 = 0

    public init(buttons: [DVDButton]) { self.buttons = buttons }
}

/// Navigation pack: the first sector of every VOBU. It holds the PCI (buttons and
/// presentation times) and the DSI (where to read next).
public struct NavPack: Sendable, Equatable {
    /// Sector of this pack, counted from the start of the VOB set.
    public var sector: UInt32 = 0
    /// Number of sectors in the VOBU after this one.
    public var remainingSectors: UInt32 = 0
    /// Distance in sectors to the next VOBU of the same cell. Nil at the end of the cell.
    public var nextVOBU: Int?
    /// 90 kHz presentation times of the VOBU.
    public var startPTS: UInt32 = 0, endPTS: UInt32 = 0
    /// True in the last VOBU of an interleaved unit, where a seamless angle change can happen.
    public var isInterleavedUnitEnd = false
    /// Distance in sectors to the next interleaved unit of each angle. Nil if there is none.
    public var seamlessAngles: [Int?] = []
    /// Distance in sectors to the matching VOBU of each angle, for angle changes with a jump.
    public var nonSeamlessAngles: [Int?] = []
    public var highlights: ButtonHighlights?
    /// False if the VOBU has no picture of its own, so the last one stays.
    public var hasVideo = true
    /// Seconds from the start of the cell to this VOBU.
    public var cellElapsed = 0.0
    /// VOBUs of the same cell at certain distances in time, for seeking. Seconds and sectors
    /// are negative before this VOBU.
    public var searchOffsets: [SearchOffset] = []

    public struct SearchOffset: Sendable, Equatable {
        public var seconds: Double
        public var sectors: Int

        public init(seconds: Double, sectors: Int) {
            self.seconds = seconds
            self.sectors = sectors
        }
    }

    public init() {}

    // Offsets in the sector
    private static let pci = 0x2D
    private static let dsi = 0x407

    public static func isNavPack(_ sector: Data) -> Bool {
        guard sector.count >= 2048 else { return false }
        let b = sector.startIndex
        func startsPacket(_ offset: Int, substream: UInt8) -> Bool {
            sector[b + offset] == 0 && sector[b + offset + 1] == 0 && sector[b + offset + 2] == 1
                && sector[b + offset + 3] == 0xBF && sector[b + offset + 6] == substream
        }
        return sector[b] == 0 && sector[b + 1] == 0 && sector[b + 2] == 1 && sector[b + 3] == 0xBA
            && startsPacket(0x26, substream: 0) && startsPacket(0x400, substream: 1)
    }

    /// Returns nil if the sector is not a navigation pack.
    public init?(_ data: Data) {
        guard Self.isNavPack(data) else { return nil }
        let base = data.startIndex
        func u8(_ offset: Int) -> Int { Int(data[base + offset]) }
        func u16(_ offset: Int) -> Int { u8(offset) << 8 | u8(offset + 1) }
        func u32(_ offset: Int) -> UInt32 { UInt32(u16(offset)) << 16 | UInt32(u16(offset + 2)) }
        /// Relative address whose top bit means "backward".
        func angleOffset(_ offset: Int) -> Int? {
            let value = u32(offset)
            let distance = Int(value & 0x7FFF_FFFF)
            guard distance != 0, distance != 0x7FFF_FFFF else { return nil }
            return value & 0x8000_0000 != 0 ? -distance : distance
        }

        let pci = Self.pci, dsi = Self.dsi
        startPTS = u32(pci + 0x0C)
        endPTS = u32(pci + 0x10)
        nonSeamlessAngles = (0..<9).map { angleOffset(pci + 0x3C + $0 * 4) }

        sector = u32(dsi + 0x04)
        remainingSectors = u32(dsi + 0x08)
        hasVideo = u32(dsi + 0x0C) != 0
        isInterleavedUnitEnd = u16(dsi + 0x20) & 0x5000 == 0x5000
        seamlessAngles = (0..<9).map { angleOffset(dsi + 0xB4 + $0 * 6) }
        let next = Int(u32(dsi + 0xEA + 0x50) & 0x3FFF_FFFF)
        nextVOBU = next == 0 || next == 0x3FFF_FFFF ? nil : next

        func bcd(_ value: Int) -> Double { Double((value >> 4) * 10 + (value & 0x0F)) }
        let frames = u8(dsi + 0x1F)
        cellElapsed = bcd(u8(dsi + 0x1C)) * 3600 + bcd(u8(dsi + 0x1D)) * 60 + bcd(u8(dsi + 0x1E))
            + bcd(frames & 0x3F) / (frames >> 6 == 1 ? 25 : 30)

        // Two tables around the addresses of the next and previous VOBU.
        let halfSeconds = [240, 120, 60, 20] + (1...15).reversed()
        func search(_ table: Int, _ list: [Int], sign: Int) -> [SearchOffset] {
            list.enumerated().compactMap { index, time in
                let distance = Int(u32(table + index * 4) & 0x3FFF_FFFF)
                guard distance != 0, distance != 0x3FFF_FFFF else { return nil }
                return SearchOffset(seconds: Double(sign * time) / 2, sectors: sign * distance)
            }
        }
        searchOffsets = search(dsi + 0xEA + 0x04, halfSeconds, sign: 1)
            + search(dsi + 0xEA + 0x58, halfSeconds.reversed(), sign: -1)

        highlights = Self.parseHighlights(pci + 0x60, u8: u8, u16: u16, u32: u32)
    }

    private static func parseHighlights(_ hli: Int, u8: (Int) -> Int, u16: (Int) -> Int,
                                        u32: (Int) -> UInt32) -> ButtonHighlights? {
        let status = u16(hli) & 0x03
        let count = min(u8(hli + 17) & 0x3F, 36)
        guard status != 0, count > 0 else { return nil }

        // The table has 36 entries. With several display modes it is split into
        // equal groups. The first group is always present.
        let buttons = (0..<count).map { index -> DVDButton in
            let e = hli + 0x2E + index * 18
            let b = (0..<8).map { UInt8(u8(e + 10 + $0)) }
            var button = DVDButton(command: DVDCommand(bytes: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7])))
            let color = u8(e) >> 6
            button.colorGroup = color == 0 ? nil : color - 1
            button.xStart = (u8(e) & 0x3F) << 4 | u8(e + 1) >> 4
            button.xEnd = (u8(e + 1) & 0x03) << 8 | u8(e + 2)
            button.activatesOnSelect = u8(e + 3) >> 6 != 0
            button.yStart = (u8(e + 3) & 0x3F) << 4 | u8(e + 4) >> 4
            button.yEnd = (u8(e + 4) & 0x03) << 8 | u8(e + 5)
            button.up = u8(e + 6) & 0x3F
            button.down = u8(e + 7) & 0x3F
            button.left = u8(e + 8) & 0x3F
            button.right = u8(e + 9) & 0x3F
            return button
        }
        var result = ButtonHighlights(buttons: buttons)
        result.isNew = status == 1
        result.startPTS = u32(hli + 2)
        result.endPTS = u32(hli + 6)
        result.forcedSelect = u8(hli + 20) & 0x3F
        result.forcedActivate = u8(hli + 21) & 0x3F
        result.colors = (0..<3).map {
            HighlightColors(selected: u32(hli + 0x16 + $0 * 8), activated: u32(hli + 0x1A + $0 * 8))
        }
        return result
    }
}
