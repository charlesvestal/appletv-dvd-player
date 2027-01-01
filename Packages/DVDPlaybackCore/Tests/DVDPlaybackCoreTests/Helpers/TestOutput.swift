import Foundation
@testable import DVDPlaybackCore

/// Records frames in place of the screen and speaker. The clock can run faster than real time.
final class TestOutput: PlaybackOutput, @unchecked Sendable {
    private struct State {
        var video: [Int64] = []
        var audio: [(time: Int64, frame: AudioFrame)] = []
        var late = 0
        var base: Int64 = 0
        var started: ContinuousClock.Instant?
    }
    private let lock = NSLock()
    private var state = State()
    private let speed: Double
    let overlay = Overlay()

    init(speed: Double = 1) { self.speed = speed }

    var videoTimes: [Int64] { lock.withLock { state.video } }
    var audioTimes: [Int64] { lock.withLock { state.audio.map(\.time) } }
    var audioFrames: [AudioFrame] { lock.withLock { state.audio.map(\.frame) } }
    var videoCount: Int { lock.withLock { state.video.count } }
    var audioCount: Int { lock.withLock { state.audio.count } }
    /// Frames that arrived after their time.
    var lateCount: Int { lock.withLock { state.late } }
    func reset() { lock.withLock { state.video = []; state.audio = []; state.late = 0 } }

    /// Frequency of the last second of sound, from its zero crossings.
    func frequency() -> Double {
        let frames = audioFrames.suffix(31)
        let samples = frames.flatMap { frame in
            frame.samples.withUnsafeBytes { raw in
                let all = raw.bindMemory(to: Float.self)
                return stride(from: 0, to: all.count, by: 2).map { all[$0] }
            }
        }
        let crossings = zip(samples, samples.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
        return Double(crossings) * 48000 / Double(samples.count)
    }

    // MARK: - PlaybackOutput

    var time: Int64 { lock.withLock { now } }
    var isRunning: Bool { lock.withLock { state.started != nil } }
    func start() throws {}
    func stop() { setRunning(false) }

    func enqueue(_ frame: VideoFrame, at time: Int64) {
        lock.withLock {
            state.video.append(time)
            overlay.setVideo(width: frame.width, height: frame.height, pixelAspect: frame.pixelAspect)
            if state.started != nil, time < now { state.late += 1 }
        }
    }

    func enqueue(_ frame: AudioFrame, at time: Int64) {
        lock.withLock {
            state.audio.append((time, frame))
            if state.started != nil, time < now { state.late += 1 }
        }
    }

    func enqueue(_ change: Overlay.Change, at time: Int64) { overlay.add(change, at: time) }

    func setRunning(_ running: Bool) {
        lock.withLock {
            state.base = now
            state.started = running ? .now : nil
        }
    }

    func flush(at time: Int64, keepsOverlay: Bool) {
        if !keepsOverlay { overlay.clear() }
        lock.withLock {
            state.base = time
            state.started = nil
        }
    }

    private var now: Int64 {
        guard let started = state.started else { return state.base }
        let elapsed = started.duration(to: .now).components
        return state.base + Int64((Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18) * 90_000 * speed)
    }
}
