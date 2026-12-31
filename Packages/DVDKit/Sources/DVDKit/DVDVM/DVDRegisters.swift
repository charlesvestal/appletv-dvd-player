import Foundation

/// DVD register file: 16 general purpose (GPRM) and 24 system (SPRM) registers.
///
/// SPRMs used here: 1 audio stream, 2 subpicture stream, 3 angle, 4 title on disc,
/// 5 title in title set, 6 PGC number, 7 chapter, 8 highlighted button (times 1024).
public struct DVDRegisters: Sendable, Equatable {
    public var gprm: [UInt16]
    public var sprm: [UInt16]
    /// Start time of GPRMs in counter mode, which count up once a second.
    private var counterStart: [TimeInterval?]

    public init() {
        gprm = [UInt16](repeating: 0, count: 16)
        sprm = [UInt16](repeating: 0, count: 24)
        counterStart = [TimeInterval?](repeating: nil, count: 16)
        sprm[0] = 0x656E  // Menu language "en"
        sprm[1] = 15      // No audio stream chosen
        sprm[2] = 62      // No subpicture chosen
        sprm[3] = 1
        sprm[4] = 1
        sprm[5] = 1
        sprm[7] = 1
        sprm[8] = 1 << 10
        sprm[12] = 0x5553 // Parental country "US"
        sprm[13] = 15     // Parental level: no limit
        sprm[14] = 0x0100 // Display: 4:3, letterbox
        sprm[16] = 0x656E // Audio language "en"
        sprm[18] = 0x656E // Subtitle language "en"
        sprm[20] = 0x01   // Region 1
    }

    public func getGPRM(_ index: Int) -> UInt16 {
        guard gprm.indices.contains(index) else { return 0 }
        guard let start = counterStart[index] else { return gprm[index] }
        let elapsed = max(0, ProcessInfo.processInfo.systemUptime - start)
        return UInt16(truncatingIfNeeded: Int(gprm[index]) + Int(elapsed))
    }

    /// Set a register. A nil `counting` keeps its current mode.
    public mutating func setGPRM(_ index: Int, value: UInt16, counting: Bool? = nil) {
        guard gprm.indices.contains(index) else { return }
        gprm[index] = value
        let isCounter = counting ?? (counterStart[index] != nil)
        counterStart[index] = isCounter ? ProcessInfo.processInfo.systemUptime : nil
    }

    public func getSPRM(_ index: Int) -> UInt16 {
        sprm.indices.contains(index) ? sprm[index] : 0
    }

    public mutating func setSPRM(_ index: Int, value: UInt16) {
        guard sprm.indices.contains(index) else { return }
        sprm[index] = value
    }

    /// Highlighted button, starting at 1.
    public var highlightedButton: Int {
        get { Int(sprm[8] >> 10) }
        set { sprm[8] = UInt16(newValue & 0x3F) << 10 }
    }

    public var angle: Int {
        get { Int(sprm[3]) }
        set { sprm[3] = UInt16(newValue) }
    }
}
