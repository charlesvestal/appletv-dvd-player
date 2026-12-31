import Testing
@testable import DVDKit
import Foundation

@Suite("VMGParser Tests")
struct VMGParserTests {

    /// Build a minimal valid VIDEO_TS.IFO with one title pointing to VTS 1.
    private func buildMinimalVMG() -> Data {
        // We need at least:
        // - 12 bytes identifier at 0x00
        // - numberOfVTS at 0x3E
        // - FP_PGC sector at 0x84
        // - TT_SRPT sector at 0xC4
        // - VMGM_PGCI_UT sector at 0xC8 (0 = none)
        // - Menu video attributes at 0x100
        // - Menu audio count at 0x102
        // - Menu subpicture count at 0x154
        //
        // FP_PGC at sector 1 (offset 2048)
        // TT_SRPT at sector 2 (offset 4096)
        // Total: 3 sectors minimum

        var data = Data(repeating: 0, count: 2048 * 3)

        // Identifier
        let id = "DVDVIDEO-VMG".data(using: .ascii)!
        data.replaceSubrange(0..<12, with: id)

        // numberOfVTS = 1 at 0x3E
        data[0x3E] = 0x00
        data[0x3F] = 0x01

        // FP_PGC sector = 1 at 0x84 (as byte offset, not sector — common format)
        // Actually per DVD spec, offset 0x84 is byte offset to FP_PGC relative to VMG
        // Let's place it at byte offset 0x400 (1024) which is within sector 0
        writeUInt32(&data, offset: 0x84, value: 0x400)

        // TT_SRPT sector = 2 at 0xC4
        writeUInt32(&data, offset: 0xC4, value: 2)

        // VMGM_PGCI_UT = 0 (no menus) at 0xC8
        writeUInt32(&data, offset: 0xC8, value: 0)

        // Menu video attributes at 0x100: MPEG2, NTSC, 4:3
        data[0x100] = 0x40 // MPEG2, NTSC, 4:3
        data[0x101] = 0x00

        // Audio count = 0 at 0x102
        data[0x102] = 0x00
        data[0x103] = 0x00

        // Subpicture count = 0 at 0x154
        data[0x154] = 0x00
        data[0x155] = 0x00

        // FP_PGC at byte offset 0x400 — minimal PGC
        writePGC(&data, baseOffset: 0x400, cellCount: 0)

        // TT_SRPT at sector 2 (byte offset 4096)
        let ttOffset = 4096
        // numTitles = 1
        writeUInt16(&data, offset: ttOffset, value: 1)
        // reserved
        writeUInt16(&data, offset: ttOffset + 2, value: 0)
        // end address
        writeUInt32(&data, offset: ttOffset + 4, value: 19) // 8 header + 12 entry - 1

        // TT_SRPT entry at ttOffset + 8 (12 bytes)
        let entryOffset = ttOffset + 8
        data[entryOffset + 0] = 0x0C   // titlePlaybackType
        data[entryOffset + 1] = 0x01   // numberOfAngles
        writeUInt16(&data, offset: entryOffset + 2, value: 3) // 3 chapters
        writeUInt16(&data, offset: entryOffset + 4, value: 0xFFFF) // parental mask
        data[entryOffset + 6] = 0x01   // vtsNumber
        data[entryOffset + 7] = 0x01   // vtsTitleNumber
        writeUInt32(&data, offset: entryOffset + 8, value: 0x1000) // startSector

        return data
    }

    /// Write a minimal PGC at baseOffset with no commands, no cells.
    private func writePGC(_ data: inout Data, baseOffset: Int, cellCount: Int) {
        // Ensure data is large enough
        while data.count < baseOffset + 236 + cellCount * 24 {
            data.append(contentsOf: Data(repeating: 0, count: 2048))
        }

        // PGC header: 236 bytes
        // Offsets within PGC:
        //   0-1: reserved
        //   2-3: next PGC number
        //   4-5: previous PGC number
        //   6-7: goUp PGC number
        //   8: still time
        //   9: pg playback mode
        //  10-73: palette (16 * 4 = 64 bytes)
        //  74-75: command table offset (0 = none)
        //  76-77: program map offset (0 = none)
        //  78-79: cell playback offset
        //  80-81: cell position offset
        //  82-97: audio stream control (8 * 2 = 16)
        //  98-225: subpicture stream control (32 * 4 = 128)
        //  226-229: playback time (4 bytes)

        // All zeros = defaults (no commands, no cells, no links)
        // The PGC parser will read 236 bytes from baseOffset
    }

    @Test("VMG identifier check rejects invalid")
    func rejectsInvalidIdentifier() {
        let data = Data(repeating: 0, count: 2048)
        #expect(throws: VMGParserError.self) {
            try VMGParser.parse(data: data)
        }
    }

    @Test("Minimal VMG parses successfully")
    func parsesMinimalVMG() throws {
        let data = buildMinimalVMG()
        let vmg = try VMGParser.parse(data: data)

        #expect(vmg.numberOfVTS == 1)
        #expect(vmg.titleSearchPointers.count == 1)
        #expect(vmg.titleSearchPointers[0].vtsNumber == 1)
        #expect(vmg.titleSearchPointers[0].vtsTitleNumber == 1)
        #expect(vmg.titleSearchPointers[0].numberOfChapters == 3)
        #expect(vmg.menus.pgcs.isEmpty)
    }

    @Test("VMG menu video attributes parse")
    func menuVideoAttributes() throws {
        let data = buildMinimalVMG()
        let vmg = try VMGParser.parse(data: data)

        #expect(vmg.menuVideoAttributes.codingMode == .mpeg2)
        #expect(vmg.menuVideoAttributes.standard == .ntsc)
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
}
