import XCTest
@testable import DVDPlaybackCore

final class PlaybackSessionTests: XCTestCase {
    func testSelectCommandCallsActivateButton() async throws {
        let nav = MockNavigator()
        let session = PlaybackSession(navigator: nav, decoder: MockTestDecoder(),
                                       output: TestOutput())
        try await session.handleRemoteCommand(.select)
        XCTAssertEqual(nav.lastCommand, .select)
    }

    func testMenuCommandCallsMenuCall() async throws {
        let nav = MockNavigator()
        let session = PlaybackSession(navigator: nav, decoder: MockTestDecoder(),
                                       output: TestOutput())
        try await session.handleRemoteCommand(.menu)
        XCTAssertEqual(nav.lastCommand, .menu)
    }

    /// The disc sends the button shapes once. They have to stay when the app comes back.
    func testRedrawKeepsButtonsAndPause() async throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../sample-generator/output/disc_13_menus/VIDEO_TS").standardizedFileURL
        try XCTSkipUnless(FileManager.default.fileExists(atPath: folder.path), "Run sample-generator/generate_all.sh")
        let output = TestOutput()
        let session = PlaybackSession(navigator: try await NativeDVDNavigator(provider: FolderProvider(folder: folder)),
                                      decoder: try LiveDVDDecoder(), output: output)
        let playback = Task.detached { try await session.start() }
        /// Ask for another button first, so that the overlay draws again.
        func showsButton() -> Bool {
            _ = output.overlay.update(at: output.time, selectedButton: 0)
            if case .image(let image?) = output.overlay.update(at: output.time, selectedButton: 1) { return image.width > 0 }
            return false
        }
        for _ in 0..<100 where !(showsButton() && session.selectedButton == 1) { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(showsButton())
        for paused in [true, false] {
            output.reset()
            session.redraw(paused: paused)
            for _ in 0..<60 where output.videoCount == 0 { try await Task.sleep(for: .milliseconds(50)) }
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertGreaterThan(output.videoCount, 0, "the picture comes again")
            XCTAssertTrue(showsButton(), "the button shapes stay")
            XCTAssertEqual(session.selectedButton, 1)
            XCTAssertEqual(session.isPaused, paused)
            XCTAssertEqual(output.isRunning, !paused)
        }
        session.stop()
        try await playback.value
    }

    func testAngleSwitchDelegates() async throws {
        let nav = MockNavigator()
        let session = PlaybackSession(navigator: nav, decoder: MockTestDecoder(),
                                       output: TestOutput())
        try await session.switchAngle(to: 2)
        XCTAssertEqual(nav.lastAngle, 2)
    }
}

final class MockNavigator: DVDNavigatorProtocol, @unchecked Sendable {
    var lastCommand: DVDRemoteCommand?
    var lastAngle: Int?

    func send(_ command: DVDRemoteCommand) async throws { lastCommand = command }
    func setAngle(_ angle: Int) async throws { lastAngle = angle }
    func getAngleInfo() async throws -> (current: Int, total: Int) { (1, 1) }
    func nextEvent() async throws -> DVDNavigationEvent { .nop }
}

final class MockTestDecoder: DVDDecoderProtocol, @unchecked Sendable {
    func decodeVideo(_ data: Data, pts: Int64?) throws -> [VideoFrame] { [] }
    func decodeAudio(_ data: Data, pts: Int64?) throws -> [AudioFrame] { [] }
    func finish() throws -> (video: [VideoFrame], audio: [AudioFrame]) { ([], []) }
    func finishVideo() throws -> [VideoFrame] { [] }
    func startAudio(_ codec: AudioCodec) throws {}
    func flush() {}
}
