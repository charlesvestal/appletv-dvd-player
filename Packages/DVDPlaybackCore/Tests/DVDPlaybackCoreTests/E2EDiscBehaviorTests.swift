#if os(macOS)
import XCTest
@testable import DVDPlaybackCore

/// Plays the menu test disc through the navigator, demuxer, decoder and session.
final class E2EDiscBehaviorTests: XCTestCase {
    private var recorder: Recorder!
    private var session: PlaybackSession!
    private var navigator: NativeDVDNavigator!
    private var playback: Task<Void, Error>!

    override func setUp() async throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../sample-generator/output/disc_13_menus/VIDEO_TS").standardizedFileURL
        try XCTSkipUnless(FileManager.default.fileExists(atPath: folder.path), "Run sample-generator/generate_all.sh")
        recorder = Recorder()
        navigator = try await NativeDVDNavigator(provider: FolderProvider(folder: folder))
        session = PlaybackSession(navigator: navigator, decoder: try LiveDVDDecoder(), audioOutput: recorder)
        session.delegate = recorder
        playback = Task { [session] in try await session!.start() }
    }

    override func tearDown() async throws {
        session?.stop()
        _ = try await playback?.value
    }

    func testMenuShowsItsPictureAndWaits() async throws {
        try await waitForMenu()
        let shown = recorder.videoCount
        XCTAssertEqual(shown, 30, "every picture of the one second menu")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(recorder.videoCount, shown, "the menu must wait")
        XCTAssertTrue(navigator.isInMenu)
        XCTAssertEqual(navigator.menuState?.highlights.buttons.count, 3)
    }

    func testButtonStartsTitleWithFirstAudioTrack() async throws {
        try await waitForMenu()
        recorder.reset()
        try await session.handleRemoteCommand(.select)
        try await wait("title audio") { self.recorder.audioCount > 200 }
        XCTAssertFalse(navigator.domain == .vmgm)
        XCTAssertEqual(recorder.frequency(), 440, accuracy: 10)
    }

    func testAudioChosenInMenuIsPlayed() async throws {
        try await waitForMenu()
        try await session.handleRemoteCommand(.select) // Title 1, which ends in the root menu
        try await wait("root menu") { self.navigator.domain == .vtsm && self.navigator.menuState != nil }
        try await waitForMenu()
        try await session.handleRemoteCommand(.down)
        try await session.handleRemoteCommand(.select) // Chapter 2, still the first track
        try await wait("title") { self.navigator.domain == .title }
        try await session.handleRemoteCommand(.menu)
        try await waitForMenu()
        try await session.handleRemoteCommand(.up)
        recorder.reset()
        try await session.handleRemoteCommand(.select) // Second audio track, then resume
        try await wait("title audio") { self.recorder.audioCount > 60 }
        XCTAssertEqual(recorder.frequency(), 880, accuracy: 20)
    }

    func testMenuButtonOpensRootMenuThenResumes() async throws {
        try await waitForMenu()
        try await session.handleRemoteCommand(.select)
        try await wait("title") { self.navigator.domain == .title }
        try await session.handleRemoteCommand(.menu)
        try await wait("root menu") { self.navigator.domain == .vtsm }
        try await waitForMenu()
        try await session.handleRemoteCommand(.menu)
        try await wait("title") { self.navigator.domain == .title }
    }

    // MARK: - Helpers

    /// Wait until a menu has loaded and nothing more is being decoded.
    private func waitForMenu() async throws {
        try await wait("menu") { self.navigator.isInMenu && self.navigator.menuState != nil }
        var last = -1
        while last != recorder.videoCount {
            last = recorder.videoCount
            try await Task.sleep(for: .milliseconds(150))
        }
    }

    private func wait(_ what: String, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting for \(what)")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(1))
        }
    }
}

/// Collects decoded frames in place of the screen and speaker.
private final class Recorder: AudioOutputProtocol, PlaybackSessionDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var video = 0
    private var audio: [AudioFrame] = []

    var videoCount: Int { lock.withLock { video } }
    var audioCount: Int { lock.withLock { audio.count } }
    func reset() { lock.withLock { video = 0; audio = [] } }

    /// Frequency of the last second of sound, from its zero crossings.
    func frequency() -> Double {
        let frames = lock.withLock { audio.suffix(31) }
        let samples = frames.flatMap { frame in
            frame.samples.withUnsafeBytes { raw in
                let all = raw.bindMemory(to: Float.self)
                return stride(from: 0, to: all.count, by: 2).map { all[$0] }
            }
        }
        let crossings = zip(samples, samples.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
        return Double(crossings) * 48000 / Double(samples.count)
    }

    var queuedFrameCount: Int { 0 }
    func enqueue(_ frame: AudioFrame) { lock.withLock { audio.append(frame) } }
    func start() throws {}
    func stop() {}

    func playbackSession(_ session: PlaybackSession, didDecodeVideoFrame frame: VideoFrame) async {
        lock.withLock { video += 1 }
    }
    func playbackSessionDidStop(_ session: PlaybackSession) async {}
    func playbackSessionDidEnterMenu(_ session: PlaybackSession) async {}
}
#endif
