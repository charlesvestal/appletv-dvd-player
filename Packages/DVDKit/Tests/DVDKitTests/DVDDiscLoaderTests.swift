import Testing
@testable import DVDKit
import Foundation

/// In-memory DVDFileProvider for testing.
struct MockFileProvider: DVDFileProvider, @unchecked Sendable {
    var files: [String: Data]

    func readFile(name: String, offset: UInt64, length: Int) async throws -> Data {
        guard let data = files[name] else {
            throw MockFileProviderError.fileNotFound(name)
        }
        let start = Int(offset)
        let end = min(start + length, data.count)
        guard start <= data.count else {
            throw MockFileProviderError.outOfRange
        }
        return data[start..<end]
    }

    func fileSize(name: String) async throws -> UInt64 {
        guard let data = files[name] else {
            throw MockFileProviderError.fileNotFound(name)
        }
        return UInt64(data.count)
    }

    func listFiles() async throws -> [DVDFileEntry] {
        files.map { DVDFileEntry(name: $0.key, size: UInt64($0.value.count)) }
    }
}

enum MockFileProviderError: Error {
    case fileNotFound(String)
    case outOfRange
}

@Suite("DVDDiscLoader Tests")
struct DVDDiscLoaderTests {

    /// Build a minimal VMG + VTS disc image in memory.
    private func buildTestDisc() -> MockFileProvider {
        var vmgData = Data(repeating: 0, count: 2048 * 3)
        let vmgId = "DVDVIDEO-VMG".data(using: .ascii)!
        vmgData.replaceSubrange(0..<12, with: vmgId)

        // numberOfVTS = 1
        writeUInt16(&vmgData, offset: 0x3E, value: 1)

        // FP_PGC at byte offset 0x400
        writeUInt32(&vmgData, offset: 0x84, value: 0x400)

        // TT_SRPT at sector 2
        writeUInt32(&vmgData, offset: 0xC4, value: 2)
        // No menus
        writeUInt32(&vmgData, offset: 0xC8, value: 0)

        // Video attributes
        vmgData[0x100] = 0x40
        vmgData[0x101] = 0x00
        writeUInt16(&vmgData, offset: 0x102, value: 0)
        writeUInt16(&vmgData, offset: 0x154, value: 0)

        // FP_PGC (minimal, all zeros except required)
        // Already zeroed out

        // TT_SRPT: 1 title
        let ttBase = 4096
        writeUInt16(&vmgData, offset: ttBase, value: 1)
        writeUInt16(&vmgData, offset: ttBase + 2, value: 0)
        writeUInt32(&vmgData, offset: ttBase + 4, value: 19)
        // Title entry
        vmgData[ttBase + 8] = 0x0C
        vmgData[ttBase + 9] = 0x01
        writeUInt16(&vmgData, offset: ttBase + 10, value: 2)
        writeUInt16(&vmgData, offset: ttBase + 12, value: 0xFFFF)
        vmgData[ttBase + 14] = 0x01  // VTS 1
        vmgData[ttBase + 15] = 0x01  // VTS title 1
        writeUInt32(&vmgData, offset: ttBase + 16, value: 0x1000)

        // Build VTS
        var vtsData = Data(repeating: 0, count: 2048 * 4)
        let vtsId = "DVDVIDEO-VTS".data(using: .ascii)!
        vtsData.replaceSubrange(0..<12, with: vtsId)

        writeUInt32(&vtsData, offset: 0xC8, value: 2) // PTT_SRPT
        writeUInt32(&vtsData, offset: 0xCC, value: 1) // PGCIT
        writeUInt32(&vtsData, offset: 0xD0, value: 0) // VTSM_PGCI_UT
        writeUInt32(&vtsData, offset: 0xE0, value: 3) // C_ADT

        vtsData[0x200] = 0x4C
        vtsData[0x201] = 0x00
        writeUInt16(&vtsData, offset: 0x202, value: 0)
        writeUInt16(&vtsData, offset: 0x254, value: 0)

        // PGCIT at sector 1
        let pgcitBase = 2048
        writeUInt16(&vtsData, offset: pgcitBase, value: 1)
        writeUInt16(&vtsData, offset: pgcitBase + 2, value: 0)
        writeUInt32(&vtsData, offset: pgcitBase + 4, value: 0)
        writeUInt32(&vtsData, offset: pgcitBase + 8, value: 0) // category
        writeUInt32(&vtsData, offset: pgcitBase + 12, value: 16) // offset

        // Minimal PGC at pgcitBase + 16 (no cells, no commands)

        // PTT_SRPT at sector 2
        let pttBase = 2048 * 2
        writeUInt16(&vtsData, offset: pttBase, value: 1)
        writeUInt16(&vtsData, offset: pttBase + 2, value: 0)
        // end address: header(8) + 1 offset(4) + 1 PTT entry(4) = 16, last byte = 15
        writeUInt32(&vtsData, offset: pttBase + 4, value: 15)
        writeUInt32(&vtsData, offset: pttBase + 8, value: 12)
        // Chapter 1: PGC 1, program 1
        writeUInt16(&vtsData, offset: pttBase + 12, value: 1)
        writeUInt16(&vtsData, offset: pttBase + 14, value: 1)

        // C_ADT at sector 3 — empty
        let cadtBase = 2048 * 3
        writeUInt16(&vtsData, offset: cadtBase, value: 0)

        return MockFileProvider(files: [
            "VIDEO_TS.IFO": vmgData,
            "VTS_01_0.IFO": vtsData,
        ])
    }

    @Test("DVDDiscLoader loads disc info")
    func loadDiscInfo() async throws {
        let provider = buildTestDisc()
        let disc = try await DVDDiscLoader.load(provider: provider)

        #expect(disc.vmg.numberOfVTS == 1)
        #expect(disc.vtsList.count == 1)
        #expect(disc.titleCount == 1)
    }

    @Test("Title lookup resolves VTS and PGC")
    func titleLookup() async throws {
        let provider = buildTestDisc()
        let disc = try await DVDDiscLoader.load(provider: provider)

        let result = disc.lookupTitle(1)
        #expect(result != nil)
        #expect(result?.vts.vtsNumber == 1)
        #expect(result?.pgcIndex == 0)
    }

    @Test("Title lookup out of range returns nil")
    func titleLookupOutOfRange() async throws {
        let provider = buildTestDisc()
        let disc = try await DVDDiscLoader.load(provider: provider)

        #expect(disc.lookupTitle(0) == nil)
        #expect(disc.lookupTitle(99) == nil)
    }

    @Test("Missing VMG throws vmgNotFound")
    func missingVMG() async {
        let provider = MockFileProvider(files: [:])
        do {
            _ = try await DVDDiscLoader.load(provider: provider)
            Issue.record("Expected error")
        } catch is DVDDiscLoaderError {
            // expected
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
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
