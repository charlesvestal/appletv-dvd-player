import Foundation

/// Shows decoded frames and plays sound against one clock.
/// Times are in 90 kHz units on the playback timeline (see PlaybackTimeline).
public protocol PlaybackOutput: AnyObject, Sendable {
    /// Time of the picture and sound being presented now.
    var time: Int64 { get }
    /// Whether the clock advances.
    var isRunning: Bool { get }
    func start() throws
    func enqueue(_ frame: VideoFrame, at time: Int64)
    func enqueue(_ frame: AudioFrame, at time: Int64)
    /// Change the subtitle or menu overlay. Nil clears it.
    func enqueue(_ overlay: Overlay.Change, at time: Int64)
    func setRunning(_ running: Bool)
    /// Drop everything that is queued, and stop the clock at a time. The last picture stays.
    func flush(at time: Int64, keepsOverlay: Bool)
    func stop()
}

extension PlaybackOutput {
    public func flush(at time: Int64) { flush(at: time, keepsOverlay: false) }
}
