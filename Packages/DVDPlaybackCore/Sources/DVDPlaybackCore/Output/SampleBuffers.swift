import CoreMedia
import CoreVideo
import Foundation

struct CoreMediaError: Error {
    let status: OSStatus

    static func check(_ status: OSStatus) throws {
        if status != noErr { throw CoreMediaError(status: status) }
    }
}

extension VideoFrame {
    /// Copy the NV12 picture into a pixel buffer marked with DVD colours and pixel shape.
    func pixelBuffer() throws -> CVPixelBuffer {
        var result: CVPixelBuffer?
        let attributes: [CFString: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        try CoreMediaError.check(CVPixelBufferCreate(
            nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            attributes as CFDictionary, &result))
        guard let buffer = result else { throw CoreMediaError(status: kCVReturnError) }

        CVPixelBufferLockBaseAddress(buffer, [])
        data.withUnsafeBytes { source in
            for (plane, start, rows) in [(0, 0, height), (1, width * height, height / 2)] {
                guard let target = CVPixelBufferGetBaseAddressOfPlane(buffer, plane), let base = source.baseAddress,
                      start + rows * width <= source.count else { continue }
                let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
                for row in 0..<rows { memcpy(target + row * stride, base + start + row * width, width) }
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])

        let attachments: [CFString: Any] = [
            kCVImageBufferPixelAspectRatioKey: [
                kCVImageBufferPixelAspectRatioHorizontalSpacingKey: pixelAspect.width,
                kCVImageBufferPixelAspectRatioVerticalSpacingKey: pixelAspect.height,
            ] as CFDictionary,
            kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_601_4,
            kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_709_2,
            // 576 lines is PAL, which has slightly different primaries from NTSC.
            kCVImageBufferColorPrimariesKey: height % 288 == 0
                ? kCVImageBufferColorPrimaries_EBU_3213 : kCVImageBufferColorPrimaries_SMPTE_C,
        ]
        CVBufferSetAttachments(buffer, attachments as CFDictionary, .shouldPropagate)
        return buffer
    }

    func sampleBuffer(at time: Int64) throws -> CMSampleBuffer {
        let buffer = try pixelBuffer()
        var format: CMVideoFormatDescription?
        try CoreMediaError.check(CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format))
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: duration, timescale: 90_000),
            presentationTimeStamp: CMTime(value: time, timescale: 90_000), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        try CoreMediaError.check(CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil, imageBuffer: buffer, formatDescription: format!,
            sampleTiming: &timing, sampleBufferOut: &sample))
        return sample!
    }
}

extension AudioFrame {
    /// Interleaved 32-bit float samples.
    func sampleBuffer(at time: Int64) throws -> CMSampleBuffer {
        let frameSize = channels * MemoryLayout<Float>.size
        var description = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(frameSize), mFramesPerPacket: 1, mBytesPerFrame: UInt32(frameSize),
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = channels == 6 ? kAudioChannelLayoutTag_MPEG_5_1_A : kAudioChannelLayoutTag_Stereo
        var format: CMAudioFormatDescription?
        try CoreMediaError.check(CMAudioFormatDescriptionCreate(
            allocator: nil, asbd: &description, layoutSize: MemoryLayout<AudioChannelLayout>.size, layout: &layout,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format))

        var block: CMBlockBuffer?
        try CoreMediaError.check(CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: samples.count, blockAllocator: nil,
            customBlockSource: nil, offsetToData: 0, dataLength: samples.count,
            flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block))
        try samples.withUnsafeBytes {
            try CoreMediaError.check(CMBlockBufferReplaceDataBytes(
                with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: $0.count))
        }
        var sample: CMSampleBuffer?
        // The sample rate as timescale keeps consecutive buffers exactly adjacent.
        let start = CMTimeConvertScale(CMTime(value: time, timescale: 90_000),
                                       timescale: Int32(sampleRate), method: .roundHalfAwayFromZero)
        try CoreMediaError.check(CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block!, formatDescription: format!,
            sampleCount: samples.count / frameSize, presentationTimeStamp: start,
            packetDescriptions: nil, sampleBufferOut: &sample))
        return sample!
    }
}
