import XCTest
@testable import DVDPlaybackCore

final class PlaybackSessionTests: XCTestCase {
    func testSelectCommandCallsActivateButton() async throws {
        let nav = MockNavigator()
        let session = PlaybackSession(navigator: nav, decoder: MockTestDecoder(),
                                       audioOutput: MockTestAudioOutput())
        try await session.handleRemoteCommand(.select)
        XCTAssertEqual(nav.lastCommand, .select)
    }

    func testMenuCommandCallsMenuCall() async throws {
        let nav = MockNavigator()
        let session = PlaybackSession(navigator: nav, decoder: MockTestDecoder(),
                                       audioOutput: MockTestAudioOutput())
        try await session.handleRemoteCommand(.menu)
        XCTAssertEqual(nav.lastCommand, .menu)
    }

    func testAngleSwitchDelegates() async throws {
        let nav = MockNavigator()
        let session = PlaybackSession(navigator: nav, decoder: MockTestDecoder(),
                                       audioOutput: MockTestAudioOutput())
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
    func flush() {}
}

final class MockTestAudioOutput: AudioOutputProtocol, @unchecked Sendable {
    var queuedFrameCount: Int = 0
    func enqueue(_ frame: AudioFrame) {}
    func start() throws {}
    func stop() {}
}
