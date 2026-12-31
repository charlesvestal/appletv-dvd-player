import XCTest
@testable import DVDPlaybackCore

/// Choosing tracks, chapters and angles, and going back, on the test discs.
final class OptionsTests: XCTestCase {
    private func open(_ disc: String, title: Int? = nil) async throws -> NativeDVDNavigator {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../sample-generator/output/\(disc)/VIDEO_TS").standardizedFileURL
        try XCTSkipUnless(FileManager.default.fileExists(atPath: url.path), "Run sample-generator/generate_all.sh")
        let navigator = try await NativeDVDNavigator(provider: FolderProvider(folder: url))
        if let title { navigator.playTitle(title) }
        try await advance(navigator)
        return navigator
    }

    /// Read until the first sector has been played.
    private func advance(_ navigator: NativeDVDNavigator) async throws {
        for _ in 0..<1000 {
            if case .navPacket = try await navigator.nextEvent() { return }
        }
        XCTFail("Nothing plays")
    }

    func testAudioTracks() async throws {
        let navigator = try await open("disc_04_multi_audio", title: 1)
        XCTAssertEqual(navigator.options.audioTracks.count, 3)
        XCTAssertEqual(navigator.options.audioTrack, 0)
        for track in [2, 1, 0] {
            navigator.selectAudioTrack(track)
            XCTAssertEqual(navigator.options.audioTrack, track)
            XCTAssertEqual(navigator.audioStreamID, 0x80 + UInt8(track))
        }
        navigator.selectAudioTrack(7) // Does not exist
        XCTAssertEqual(navigator.options.audioTrack, 0)
    }

    func testSubtitles() async throws {
        let navigator = try await open("disc_05_subtitles", title: 1)
        let track = try XCTUnwrap(navigator.options.subtitleTracks.first)
        navigator.selectSubtitleTrack(track.id)
        XCTAssertEqual(navigator.options.subtitleTrack, track.id)
        XCTAssertEqual(navigator.subpictureStream?.showsAll, true)
        navigator.selectSubtitleTrack(nil)
        XCTAssertNil(navigator.options.subtitleTrack)
        XCTAssertEqual(navigator.subpictureStream?.showsAll, false)
    }

    func testChapters() async throws {
        let navigator = try await open("disc_03_multi_chapter", title: 1)
        let count = navigator.options.chapterCount
        XCTAssertGreaterThan(count, 2)
        for (command, chapter) in [(DVDRemoteCommand.nextChapter, 2), (.nextChapter, 3), (.previousChapter, 2),
                                   (.previousChapter, 1), (.previousChapter, 1)] {
            try await navigator.send(command)
            try await advance(navigator)
            XCTAssertEqual(navigator.options.chapter, chapter)
        }
    }

    func testAngles() async throws {
        let navigator = try await open("disc_10_multi_angle", title: 1)
        XCTAssertGreaterThan(navigator.options.angleCount, 1)
        try await navigator.setAngle(2)
        XCTAssertEqual(navigator.options.angle, 2)
        try await navigator.setAngle(99)
        XCTAssertEqual(navigator.options.angle, navigator.options.angleCount)
    }

    /// From the film to the menu, and then out of the player.
    func testGoBack() async throws {
        let navigator = try await open("disc_13_menus", title: 1)
        XCTAssertFalse(navigator.options.isInMenu)
        XCTAssertTrue(navigator.goBack())
        try await advance(navigator)
        XCTAssertTrue(navigator.options.isInMenu)
        XCTAssertTrue(navigator.options.hasButtons)
        XCTAssertTrue(navigator.options.canResume)
        XCTAssertFalse(navigator.goBack())

        // The first button returns to the film. Back shows the menu again.
        try await navigator.send(.up)
        try await navigator.send(.select)
        try await advance(navigator)
        XCTAssertFalse(navigator.options.isInMenu)
        XCTAssertTrue(navigator.goBack())
        try await advance(navigator)
        XCTAssertTrue(navigator.options.isInMenu)
        XCTAssertFalse(navigator.goBack())
    }

    func testGoBackWithoutMenu() async throws {
        let navigator = try await open("disc_01_minimal_single_title", title: 1)
        XCTAssertFalse(navigator.goBack())
    }
}
