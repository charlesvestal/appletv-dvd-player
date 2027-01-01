import Foundation

/// Converts disc timestamps, which restart at every jump, to one timeline that only moves
/// forward. All times are in 90 kHz units.
struct PlaybackTimeline {
    static let second: Int64 = 90_000

    /// End of the last VOBU.
    private(set) var end: Int64
    /// Whether the disc's timestamps restarted at the last VOBU.
    private(set) var didRestart = false
    private var offset: Int64 = 0
    private var nextVideo: Int64?
    /// Counted in samples. Many blocks are not a whole number of 90 kHz units long, and rounding
    /// each one would add up to a gap.
    private var nextAudio: (sample: Int64, rate: Int64)?

    init(start: Int64 = 0) {
        end = start
        offset = start
    }

    /// Start a VOBU that is presented from `start` to `stop` on the disc's clock.
    /// Returns its start on the timeline.
    /// - Parameter now: Time being presented, or nil if the clock is stopped.
    mutating func beginVOBU(start: UInt32, stop: UInt32, now: Int64?) -> Int64 {
        // Allow small rounding differences between neighbouring VOBUs.
        didRestart = abs(Int64(start) + offset - end) > Self.second / 20
        if didRestart { offset = end - Int64(start) }
        // Reading fell behind, or a still ended. Leave time to fill the queues again.
        if let now, Int64(start) + offset < now { offset = now + Self.second / 5 - Int64(start) }
        let mapped = Int64(start) + offset
        end = mapped + max(0, Int64(stop) - Int64(start))
        return mapped
    }

    /// Convert a timestamp before decoding. Frames can leave the decoder after the next jump.
    func map(_ pts: Int64?) -> Int64? { pts.map { $0 + offset } }

    /// Most frames have no timestamp of their own and follow the one before.
    /// Nil means the time is unknown and the frame cannot be shown.
    mutating func time(of frame: VideoFrame) -> Int64? {
        guard let time = frame.pts ?? nextVideo else { return nil }
        nextVideo = time + frame.duration
        return time
    }

    mutating func time(of frame: AudioFrame) -> Int64? {
        let rate = Int64(frame.sampleRate)
        guard rate > 0 else { return nil }
        var sample = frame.pts.map { Self.scale($0, by: rate, over: Self.second) }
        // Rounded timestamps would leave gaps of a sample, which are audible.
        if let next = nextAudio, next.rate == rate, sample.map({ abs($0 - next.sample) < rate / 100 }) ?? true {
            sample = next.sample
        }
        guard let sample else { return nil }
        nextAudio = (sample + Int64(frame.sampleCount), rate)
        return Self.scale(sample, by: Self.second, over: rate)
    }

    /// Rounded to the nearest whole number.
    private static func scale(_ value: Int64, by factor: Int64, over divisor: Int64) -> Int64 {
        let product = value * factor
        return (product + (product < 0 ? -divisor : divisor) / 2) / divisor
    }

    /// Forget the last audio time. Call when the audio track changes.
    mutating func resetAudio() { nextAudio = nil }
}
