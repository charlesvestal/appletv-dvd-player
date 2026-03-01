import XCTest
@testable import DVDPlaybackCore

final class DVDSourceTests: XCTestCase {
    func testParsesVideoTSDirectorySMBURL() throws {
        let source = try DVDSource(url: URL(string: "smb://nas.local/Movies/MY_DISC/VIDEO_TS/")!)
        XCTAssertEqual(source.kind, .videoTSDirectory)
        XCTAssertEqual(source.host, "nas.local")
        XCTAssertEqual(source.share, "Movies")
        XCTAssertEqual(source.path, "MY_DISC/VIDEO_TS/")
    }

    func testParsesISOFileSMBURL() throws {
        let source = try DVDSource(url: URL(string: "smb://nas.local/Media/MY_DISC.iso")!)
        XCTAssertEqual(source.kind, .iso)
        XCTAssertEqual(source.host, "nas.local")
        XCTAssertEqual(source.share, "Media")
        XCTAssertEqual(source.path, "MY_DISC.iso")
    }

    func testRejectsNonSMBScheme() {
        XCTAssertThrowsError(try DVDSource(url: URL(string: "https://example.com/disc.iso")!))
    }

    func testExtractsCredentials() throws {
        let source = try DVDSource(url: URL(string: "smb://user:pass@nas.local/Share/disc.iso")!)
        XCTAssertEqual(source.user, "user")
        XCTAssertEqual(source.password, "pass")
    }

    func testServerURL() throws {
        let source = try DVDSource(url: URL(string: "smb://nas.local/Movies/disc.iso")!)
        XCTAssertEqual(source.serverURL.absoluteString, "smb://nas.local")
    }
}
