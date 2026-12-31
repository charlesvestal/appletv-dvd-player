import Foundation

/// Decoder that produces no frames. Used in builds without FFmpeg.
public final class DVDDecoder: DVDDecoderProtocol, @unchecked Sendable {
    public init() {}
    public func decodeVideo(_ data: Data, pts: Int64?) throws -> [VideoFrame] { [] }
    public func decodeAudio(_ data: Data, pts: Int64?) throws -> [AudioFrame] { [] }
    public func finish() throws -> (video: [VideoFrame], audio: [AudioFrame]) { ([], []) }
    public func flushAudio() {}
    public func flush() {}
}
