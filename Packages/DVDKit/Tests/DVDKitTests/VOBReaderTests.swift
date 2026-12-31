import Testing
@testable import DVDKit
import Foundation

/// Mock DVDFileProvider for VOBReader tests.
private final class MockVOBProvider: DVDFileProvider, @unchecked Sendable {
    let files: [String: Data]

    init(files: [String: Data]) {
        self.files = files
    }

    func readFile(name: String, offset: UInt64, length: Int) async throws -> Data {
        guard let data = files[name] else { throw MockError.fileNotFound(name) }
        let start = Int(offset)
        let end = min(start + length, data.count)
        guard start < data.count else { throw MockError.outOfRange }
        return Data(data[start..<end])
    }

    func fileSize(name: String) async throws -> UInt64 {
        guard let data = files[name] else { throw MockError.fileNotFound(name) }
        return UInt64(data.count)
    }

    func listFiles() async throws -> [DVDFileEntry] {
        files.map { DVDFileEntry(name: $0.key, size: UInt64($0.value.count)) }
    }

    enum MockError: Error {
        case fileNotFound(String)
        case outOfRange
    }
}

@Suite("VOBReader Tests", .serialized)
struct VOBReaderTests {

    @Test("Reads a single sector correctly")
    func readSector() async throws {
        // Create a small VOB file (10 sectors)
        var fileData = Data(repeating: 0, count: 10 * 2048)
        // Write a marker at sector 5
        fileData[5 * 2048] = 0xDE
        fileData[5 * 2048 + 1] = 0xAD

        let provider = MockVOBProvider(files: ["VTS_01_1.VOB": fileData])
        let reader = VOBReader(provider: provider)

        let map = VOBFileMap(regions: [
            .init(filename: "VTS_01_1.VOB", startSector: 0, sectorCount: 10)
        ])
        await reader.setFileMap(map)

        let data = try await reader.readSector(5)
        #expect(data.count == 2048)
        #expect(data[data.startIndex] == 0xDE)
        #expect(data[data.startIndex + 1] == 0xAD)
    }

    @Test("Read-ahead caches subsequent sectors")
    func readAhead() async throws {
        var fileData = Data(repeating: 0, count: 100 * 2048)
        fileData[2048] = 0x42 // marker in sector 1

        let provider = MockVOBProvider(files: ["VTS_01_1.VOB": fileData])
        let reader = VOBReader(provider: provider)

        let map = VOBFileMap(regions: [
            .init(filename: "VTS_01_1.VOB", startSector: 0, sectorCount: 100)
        ])
        await reader.setFileMap(map)

        // Read sector 0 → triggers prefetch of ~64 sectors
        _ = try await reader.readSector(0)

        // Sector 1 should be cached now (part of read-ahead)
        let data = try await reader.readSector(1)
        #expect(data[data.startIndex] == 0x42)
    }

    /// Every sector holds its own number, across two files and in any order.
    @Test("Reads the right sectors across files and jumps")
    func readsAcrossFiles() async throws {
        func file(_ sectors: Range<UInt32>) -> Data {
            var data = Data()
            for sector in sectors {
                data += withUnsafeBytes(of: sector.bigEndian) { Data($0) } + Data(count: 2044)
            }
            return data
        }
        let reader = VOBReader(provider: MockVOBProvider(files: ["A": file(0..<300), "B": file(300..<6000)]))
        await reader.setFileMap(VOBFileMap(regions: [
            .init(filename: "A", startSector: 0, sectorCount: 300),
            .init(filename: "B", startSector: 300, sectorCount: 5700),
        ]))
        for sector: UInt32 in Array(250..<800) + [5999, 0, 4200, 255, 256, 299, 300, 511, 512] {
            let data = try await reader.readSector(sector)
            #expect(data.count == 2048)
            #expect(data.prefix(4).reduce(0) { $0 << 8 | UInt32($1) } == sector)
        }
        await #expect(throws: VOBReaderError.self) { try await reader.readSector(6000) }
    }

    @Test("Throws when no file map set")
    func noFileMap() async {
        let provider = MockVOBProvider(files: [:])
        let reader = VOBReader(provider: provider)

        do {
            _ = try await reader.readSector(0)
            Issue.record("Expected error")
        } catch {
            // Expected
        }
    }
}
