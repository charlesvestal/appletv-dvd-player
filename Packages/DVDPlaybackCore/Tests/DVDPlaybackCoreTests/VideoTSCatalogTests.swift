import XCTest
@testable import DVDPlaybackCore

final class VideoTSCatalogTests: XCTestCase {
    func testDiscoversIFOAndVOBFiles() throws {
        let entries: [VideoTSCatalog.FileEntry] = [
            .init(name: "VIDEO_TS.IFO", size: 12288),
            .init(name: "VIDEO_TS.VOB", size: 163840),
            .init(name: "VTS_01_0.IFO", size: 32768),
            .init(name: "VTS_01_1.VOB", size: 1_073_741_824),
            .init(name: ".DS_Store", size: 4096),
        ]
        let catalog = VideoTSCatalog(entries: entries)

        XCTAssertTrue(catalog.contains("VIDEO_TS.IFO"))
        XCTAssertTrue(catalog.contains("VTS_01_1.VOB"))
        XCTAssertFalse(catalog.contains(".DS_Store"))
        XCTAssertEqual(catalog.ifoFiles.count, 2)
        XCTAssertEqual(catalog.vobFiles.count, 2)
    }

    func testIsCaseInsensitive() throws {
        let entries: [VideoTSCatalog.FileEntry] = [
            .init(name: "video_ts.ifo", size: 12288),
        ]
        let catalog = VideoTSCatalog(entries: entries)
        XCTAssertTrue(catalog.contains("VIDEO_TS.IFO"))
    }

    func testParsesFromSMBDirectoryListing() async throws {
        let mock = MockDirectoryClient()
        mock.listing = [
            "VIDEO_TS.IFO": 12288,
            "VIDEO_TS.VOB": 163840,
            "VTS_01_0.IFO": 32768,
            "VTS_01_1.VOB": 1_073_741_824,
        ]
        let catalog = try await VideoTSCatalog.fromSMBDirectory(client: mock, path: "MOVIE/VIDEO_TS")
        XCTAssertEqual(catalog.ifoFiles.count, 2)
    }
}

final class MockDirectoryClient: SMBDirectoryListable, @unchecked Sendable {
    var listing: [String: Int64] = [:]

    func contentsOfDirectory(atPath path: String) async throws -> [[URLResourceKey: Any]] {
        listing.map { name, size in
            [.nameKey: name, .fileSizeKey: NSNumber(value: size)]
        }
    }
}
