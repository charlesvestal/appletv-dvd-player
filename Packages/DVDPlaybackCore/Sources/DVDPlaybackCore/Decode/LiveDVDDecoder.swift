import Foundation

#if HAS_DVD_BRIDGES

/// Real DVD decoder backed by FFmpeg via the CFFmpegBridge C API.
/// Decodes MPEG-2 video to NV12 and AC3/DTS audio to float32 stereo.
public final class LiveDVDDecoder: DVDDecoderProtocol, @unchecked Sendable {
    private let decoder: OpaquePointer
    private let lock = NSLock()

    public init() throws {
        guard let dec = cffdecoder_create() else {
            throw DecoderError.initFailed
        }
        self.decoder = dec
    }

    deinit {
        cffdecoder_destroy(decoder)
    }

    public func decodeVideoPacket(_ data: Data, pts: Int64) throws -> VideoFrame? {
        lock.lock()
        defer { lock.unlock() }

        let result = data.withUnsafeBytes { rawBuf -> Int32 in
            guard let ptr = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return -1 }
            return cffdecoder_send_video_packet(decoder, ptr, Int32(data.count), pts)
        }
        guard result >= 0 else { return nil }

        var cFrame = CFFVideoFrame()
        let recvResult = cffdecoder_recv_video_frame(decoder, &cFrame)
        guard recvResult >= 0 else { return nil }
        defer { cffdecoder_free_video_frame(&cFrame) }

        let frameData = Data(bytes: cFrame.nv12Data, count: Int(cFrame.nv12DataSize))
        return VideoFrame(
            width: Int(cFrame.width),
            height: Int(cFrame.height),
            data: frameData,
            pts: cFrame.pts,
            isNV12: true
        )
    }

    public func decodeAudioPacket(_ data: Data, pts: Int64) throws -> AudioFrame? {
        lock.lock()
        defer { lock.unlock() }

        let result = data.withUnsafeBytes { rawBuf -> Int32 in
            guard let ptr = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return -1 }
            return cffdecoder_send_audio_packet(decoder, ptr, Int32(data.count), pts)
        }
        guard result >= 0 else { return nil }

        var cFrame = CFFAudioFrame()
        let recvResult = cffdecoder_recv_audio_frame(decoder, &cFrame)
        guard recvResult >= 0 else { return nil }
        defer { cffdecoder_free_audio_frame(&cFrame) }

        let byteCount = Int(cFrame.sampleCount) * Int(cFrame.channels) * MemoryLayout<Float>.size
        let samples = Data(bytes: cFrame.samples, count: byteCount)
        return AudioFrame(
            samples: samples,
            sampleRate: Int(cFrame.sampleRate),
            channels: Int(cFrame.channels),
            pts: cFrame.pts
        )
    }

    public func flush() {
        lock.lock()
        defer { lock.unlock() }
        cffdecoder_flush(decoder)
    }
}
#endif

public enum DecoderError: Error {
    case initFailed
}
