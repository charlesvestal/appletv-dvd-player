import Foundation

public struct VideoFrame: Sendable {
    public let width: Int
    public let height: Int
    public let data: Data
    /// 90 kHz timestamp, or nil if the stream gave none for this frame.
    public let pts: Int64?
    public let isNV12: Bool

    public init(width: Int, height: Int, data: Data, pts: Int64?, isNV12: Bool) {
        self.width = width; self.height = height
        self.data = data; self.pts = pts; self.isNV12 = isNV12
    }
}

public struct AudioFrame: Sendable {
    public let samples: Data
    public let sampleRate: Int
    public let channels: Int
    /// 90 kHz timestamp, or nil if the stream gave none for this frame.
    public let pts: Int64?

    public init(samples: Data, sampleRate: Int, channels: Int, pts: Int64?) {
        self.samples = samples; self.sampleRate = sampleRate
        self.channels = channels; self.pts = pts
    }
}

public protocol DVDDecoderProtocol: Sendable {
    /// Decode a chunk of elementary stream data. One chunk can complete any number of frames.
    func decodeVideo(_ data: Data, pts: Int64?) throws -> [VideoFrame]
    func decodeAudio(_ data: Data, pts: Int64?) throws -> [AudioFrame]
    /// Return the frames still buffered at the end of the stream, then reset.
    func finish() throws -> (video: [VideoFrame], audio: [AudioFrame])
    func flush()
}
