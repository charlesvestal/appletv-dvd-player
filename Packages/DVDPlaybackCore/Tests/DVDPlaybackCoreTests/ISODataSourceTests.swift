import XCTest
@testable import DVDPlaybackCore

final class ISODataSourceTests: XCTestCase {
    func testReadsLogicalSectorFromISO() async throws {
        let backingData = Data(repeating: 0x00, count: 2048 * 17)
            + Data(repeating: 0xCD, count: 2048)
        let mock = MockSeekableDataSource(data: backingData)
        let iso = ISODataSource(reader: mock)

        let sector = try await iso.readSector(17)
        XCTAssertEqual(sector.count, 2048)
        XCTAssertEqual(sector.first, 0xCD)
    }

    func testReadsMultipleSectors() async throws {
        let backingData = Data(repeating: 0xAB, count: 2048 * 100)
        let mock = MockSeekableDataSource(data: backingData)
        let iso = ISODataSource(reader: mock)

        let data = try await iso.readSectors(offset: 10, count: 5)
        XCTAssertEqual(data.count, 2048 * 5)
    }
}

final class MockSeekableDataSource: SeekableDataSource, @unchecked Sendable {
    let data: Data

    init(data: Data) { self.data = data }

    func read(offset: Int64, length: Int) async throws -> Data {
        let start = Int(offset)
        let end = min(start + length, data.count)
        guard start < data.count else { return Data() }
        return data.subdata(in: start..<end)
    }

    func fileSize() async throws -> Int64 { Int64(data.count) }
}
