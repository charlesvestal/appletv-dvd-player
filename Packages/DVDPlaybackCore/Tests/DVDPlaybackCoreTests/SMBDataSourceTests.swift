import XCTest
@testable import DVDPlaybackCore

final class SMBDataSourceTests: XCTestCase {
    func testReadsDataAtOffset() async throws {
        let mock = MockSMBClient()
        mock.fileContents["movie.iso"] = Data(repeating: 0xAB, count: 4096)
        let source = SMBDataSource(client: mock, path: "movie.iso")

        let chunk = try await source.read(offset: 2048, length: 2048)
        XCTAssertEqual(chunk.count, 2048)
        XCTAssertEqual(chunk.first, 0xAB)
    }

    func testReportsFileSize() async throws {
        let mock = MockSMBClient()
        mock.fileContents["movie.iso"] = Data(count: 8_000_000)
        let source = SMBDataSource(client: mock, path: "movie.iso")

        let size = try await source.fileSize()
        XCTAssertEqual(size, 8_000_000)
    }
}

final class MockSMBClient: SMBClientProtocol, @unchecked Sendable {
    var fileContents: [String: Data] = [:]

    func contents(atPath path: String, range: Range<UInt64>?) async throws -> Data {
        guard let data = fileContents[path] else { throw URLError(.fileDoesNotExist) }
        guard let range else { return data }
        let start = Int(range.lowerBound)
        let end = min(Int(range.upperBound), data.count)
        return data.subdata(in: start..<end)
    }

    func attributesOfItem(atPath path: String) async throws -> [URLResourceKey: Any] {
        guard let data = fileContents[path] else { throw URLError(.fileDoesNotExist) }
        return [.fileSizeKey: NSNumber(value: data.count)]
    }

    func contentsOfDirectory(atPath path: String) async throws -> [[URLResourceKey: Any]] {
        []
    }
}
