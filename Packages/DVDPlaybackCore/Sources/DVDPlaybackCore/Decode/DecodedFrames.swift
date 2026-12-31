import Foundation

public struct VideoFrame: Sendable {
    public let width: Int
    public let height: Int
    /// NV12: the luma plane, then interleaved chroma. Rows have no padding.
    public let data: Data
    /// 90 kHz timestamp, or nil if the stream gave none for this frame.
    public let pts: Int64?
    /// In 90 kHz units.
    public let duration: Int64
    /// Shape of one pixel. DVD pixels are not square.
    public let pixelAspect: PixelAspect

    public struct PixelAspect: Sendable, Equatable {
        public var width: Int, height: Int
        public init(width: Int, height: Int) { self.width = width; self.height = height }
    }

    public init(width: Int, height: Int, data: Data, pts: Int64?, duration: Int64 = 3003,
                pixelAspect: PixelAspect = PixelAspect(width: 1, height: 1)) {
        self.width = width; self.height = height
        self.data = data; self.pts = pts
        self.duration = duration; self.pixelAspect = pixelAspect
    }
}

public struct AudioFrame: Sendable {
    /// Interleaved 32-bit float samples. Six channels are left, right, centre, LFE, left surround,
    /// right surround.
    public let samples: Data
    public let sampleRate: Int
    public let channels: Int
    /// 90 kHz timestamp, or nil if the stream gave none for this frame.
    public let pts: Int64?

    public init(samples: Data, sampleRate: Int, channels: Int, pts: Int64?) {
        self.samples = samples; self.sampleRate = sampleRate
        self.channels = channels; self.pts = pts
    }

    /// In 90 kHz units.
    public var duration: Int64 {
        guard sampleRate > 0, channels > 0 else { return 0 }
        return Int64(samples.count / (4 * channels)) * 90_000 / Int64(sampleRate)
    }
}

public enum AudioCodec: Sendable, Equatable {
    case ac3, dts, mpeg, lpcm

    /// Codec of a DVD audio stream, from the ID that `PESDemuxer` uses.
    public init(streamID: UInt8) {
        switch streamID {
        case 0x88...0x8F: self = .dts
        case 0xA0...0xA7: self = .lpcm
        case 0xC0...0xDF: self = .mpeg
        default: self = .ac3
        }
    }
}

public protocol DVDDecoderProtocol: Sendable {
    /// Decode a chunk of elementary stream data. One chunk can complete any number of frames.
    func decodeVideo(_ data: Data, pts: Int64?) throws -> [VideoFrame]
    func decodeAudio(_ data: Data, pts: Int64?) throws -> [AudioFrame]
    /// Return the frames still buffered at the end of the stream, then reset.
    func finish() throws -> (video: [VideoFrame], audio: [AudioFrame])
    /// Same, for the pictures only. The sound continues.
    func finishVideo() throws -> [VideoFrame]
    /// Drop buffered audio and expect this codec from now on. Call when the audio track changes.
    func startAudio(_ codec: AudioCodec) throws
    func flush()
}
