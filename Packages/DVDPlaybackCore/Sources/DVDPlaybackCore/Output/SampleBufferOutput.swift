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

    public var isRunning: Bool { synchronizer.rate != 0 }

    public func start() throws {
        #if !os(macOS)
        try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try AVAudioSession.sharedInstance().setActive(true)
        #endif
    }

    public func setRunning(_ running: Bool) { synchronizer.rate = running ? 1 : 0 }

    public func flush(at time: Int64) {
        synchronizer.setRate(0, time: CMTime(value: time, timescale: 90_000))
        video.flush()
        audio.flush()
        overlay.clear()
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
