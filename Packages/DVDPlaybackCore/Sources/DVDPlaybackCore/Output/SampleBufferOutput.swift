import AVFoundation
import os

private let log = Logger(subsystem: "com.dvdplayer", category: "Output")

/// Plays frames with AVFoundation. One synchronizer drives picture and sound, so the system
/// corrects for the delay of the TV, receiver or headphones.
public final class SampleBufferOutput: PlaybackOutput, @unchecked Sendable {
    /// Add this layer to a view to see the picture. It keeps the aspect ratio of the disc.
    public let layer = AVSampleBufferDisplayLayer()
    /// Subtitles and menu highlights. See PlayerLayer.
    let overlay = Overlay()
    private let video: AVSampleBufferVideoRenderer
    private let audio = AVSampleBufferAudioRenderer()
    private let synchronizer = AVSampleBufferRenderSynchronizer()

    @MainActor
    public init(volume: Float = 1) {
        layer.videoGravity = .resizeAspect
        video = layer.sampleBufferRenderer
        audio.volume = volume
        // The session starts the clock when enough is queued. Menus can be silent, so do not
        // wait for sound.
        synchronizer.delaysRateChangeUntilHasSufficientMediaData = false
        synchronizer.addRenderer(video)
        synchronizer.addRenderer(audio)
    }

    public var time: Int64 {
        CMTimeConvertScale(synchronizer.currentTime(), timescale: 90_000, method: .default).value
    }

    /// Pictures shown and pictures that came too late for the screen, for diagnosis.
    public func pictureCounts() async -> (total: Int, dropped: Int)? {
        guard #available(macOS 14.4, *), let metrics = await video.videoPerformanceMetrics else { return nil }
        return (metrics.totalNumberOfFrames, metrics.numberOfDroppedFrames)
    }

    public var isRunning: Bool { synchronizer.rate != 0 }

    /// Turn on the audio session. Returns how many channels the TV or receiver can play.
    public static func prepareAudio() throws -> Int {
        #if os(macOS)
        return 2
        #else
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .moviePlayback)
        try session.setSupportsMultichannelContent(true)
        try session.setActive(true)
        let channels = session.maximumOutputNumberOfChannels
        // If this fails, the system mixes the channels down.
        if channels >= 6 { try? session.setPreferredOutputNumberOfChannels(6) }
        return channels
        #endif
    }

    public func start() throws { _ = try Self.prepareAudio() }

    public func setRunning(_ running: Bool) { synchronizer.rate = running ? 1 : 0 }

    public func flush(at time: Int64, keepsOverlay: Bool) {
        synchronizer.setRate(0, time: CMTime(value: time, timescale: 90_000))
        video.flush()
        audio.flush()
        if !keepsOverlay { overlay.clear() }
    }

    public func stop() {
        synchronizer.rate = 0
        video.flush()
        audio.flush()
        overlay.clear()
    }

    public func enqueue(_ frame: VideoFrame, at time: Int64) {
        if video.status == .failed || video.requiresFlushToResumeDecoding {
            log.error("Video renderer reset: \(String(describing: self.video.error))")
            video.flush()
        }
        overlay.setVideo(width: frame.width, height: frame.height, pixelAspect: frame.pixelAspect)
        do {
            video.enqueue(try frame.sampleBuffer(at: time))
        } catch {
            log.error("Video frame dropped: \(error)")
        }
    }

    public func enqueue(_ change: Overlay.Change, at time: Int64) { overlay.add(change, at: time) }

    public func enqueue(_ frame: AudioFrame, at time: Int64) {
        if audio.status == .failed {
            log.error("Audio renderer reset: \(String(describing: self.audio.error))")
            audio.flush()
        }
        do {
            audio.enqueue(try frame.sampleBuffer(at: time))
        } catch {
            log.error("Audio frame dropped: \(error)")
        }
    }
}
