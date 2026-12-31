import Foundation

#if HAS_DVD_BRIDGES || HAS_FFMPEG_BRIDGE
#if canImport(CFFmpegBridge)
import CFFmpegBridge
#endif

/// DVD decoder backed by FFmpeg.
/// Decodes MPEG-2 video to NV12 and AC3 audio to interleaved float32 stereo.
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

    public func decodeVideo(_ data: Data, pts: Int64?) throws -> [VideoFrame] {
        lock.withLock { feed(data, pts: pts, send: cffdecoder_send_video, receive: receiveVideo) }
    }

    public func decodeAudio(_ data: Data, pts: Int64?) throws -> [AudioFrame] {
        lock.withLock { feed(data, pts: pts, send: cffdecoder_send_audio, receive: receiveAudio) }
    }

    public func finish() throws -> (video: [VideoFrame], audio: [AudioFrame]) {
        lock.withLock {
            var consumed: Int32 = 0
            _ = cffdecoder_send_video(decoder, nil, 0, noPTS, &consumed)
            var video = receiveVideo()
            _ = cffdecoder_end_video(decoder)
            video += receiveVideo()

            _ = cffdecoder_send_audio(decoder, nil, 0, noPTS, &consumed)
            var audio = receiveAudio()
            _ = cffdecoder_end_audio(decoder)
            audio += receiveAudio()

            cffdecoder_flush(decoder)
            return (video, audio)
        }
    }

    public func flush() {
        lock.withLock { cffdecoder_flush(decoder) }
    }

    public func flushAudio() {
        lock.withLock { cffdecoder_flush_audio(decoder) }
    }

    // MARK: - Private (call with the lock held)

    private typealias SendFunction =
        (OpaquePointer?, UnsafePointer<UInt8>?, Int32, Int64, UnsafeMutablePointer<Int32>?) -> Int32

    private func feed<Frame>(_ data: Data, pts: Int64?, send: SendFunction,
                             receive: () -> [Frame]) -> [Frame] {
        var frames: [Frame] = []
        data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            var offset = 0
            // The timestamp belongs to the first frame that starts in this chunk.
            var nextPTS = pts ?? noPTS
            while offset < raw.count {
                var consumed: Int32 = 0
                let result = send(decoder, base + offset, Int32(raw.count - offset), nextPTS, &consumed)
                offset += Int(consumed)
                if consumed > 0 { nextPTS = noPTS }
                if result == 1 { frames += receive() }
                // A corrupt frame returns an error; keep going with the data after it.
                if consumed == 0 && result != 1 { break }
            }
        }
        return frames
    }

    private func receiveVideo() -> [VideoFrame] {
        var frames: [VideoFrame] = []
        var frame = CFFVideoFrame()
        while cffdecoder_recv_video_frame(decoder, &frame) >= 0 {
            frames.append(VideoFrame(
                width: Int(frame.width),
                height: Int(frame.height),
                data: Data(bytes: frame.nv12Data, count: Int(frame.nv12DataSize)),
                pts: frame.pts == noPTS ? nil : frame.pts,
                duration: frame.duration,
                pixelAspect: .init(width: Int(frame.aspectWidth), height: Int(frame.aspectHeight))))
            cffdecoder_free_video_frame(&frame)
        }
        return frames
    }

    private func receiveAudio() -> [AudioFrame] {
        var frames: [AudioFrame] = []
        var frame = CFFAudioFrame()
        while cffdecoder_recv_audio_frame(decoder, &frame) >= 0 {
            let byteCount = Int(frame.sampleCount) * Int(frame.channels) * MemoryLayout<Float>.size
            frames.append(AudioFrame(
                samples: Data(bytes: frame.samples, count: byteCount),
                sampleRate: Int(frame.sampleRate),
                channels: Int(frame.channels),
                pts: frame.pts == noPTS ? nil : frame.pts))
            cffdecoder_free_audio_frame(&frame)
        }
        return frames
    }
}

/// Same value as FFmpeg's AV_NOPTS_VALUE.
private let noPTS = Int64.min
#endif

public enum DecoderError: Error {
    case initFailed
}
