import Foundation

/// Placeholder decoder - real implementation will use CFFmpegBridge when FFmpeg is built
public final class DVDDecoder: DVDDecoderProtocol, @unchecked Sendable {
    public init() {}

    public func decodeVideoPacket(_ data: Data, pts: Int64) throws -> VideoFrame? {
        // TODO: implement with CFFmpegBridge
        nil
    }

    public func decodeAudioPacket(_ data: Data, pts: Int64) throws -> AudioFrame? {
        // TODO: implement with CFFmpegBridge
        nil
    }

    public func flush() {
        // TODO: implement with CFFmpegBridge
    }
}
