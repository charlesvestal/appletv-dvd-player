import Foundation
import CoreVideo

#if canImport(MetalKit)
import Metal
import MetalKit
import QuartzCore
#endif

public enum RendererError: Error {
    case noMetalDevice
    case pixelBufferCreationFailed
    case shaderCompilationFailed
}

public final class DVDVideoRenderer: @unchecked Sendable {
    /// Creates an NV12 biplanar CVPixelBuffer from a VideoFrame. Testable without GPU.
    public static func createPixelBuffer(from frame: VideoFrame) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [kCVPixelBufferMetalCompatibilityKey: true]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            frame.width, frame.height,
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            attrs as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let buffer = pixelBuffer else {
            throw RendererError.pixelBufferCreationFailed
        }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }

        // Copy row-by-row to handle CVPixelBuffer stride != width
        let srcWidth = frame.width
        let yPlaneSize = srcWidth * frame.height

        // Y plane
        if let yDest = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) {
            let yStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
            let dst = yDest.assumingMemoryBound(to: UInt8.self)
            for row in 0..<frame.height {
                let srcOffset = row * srcWidth
                let dstOffset = row * yStride
                guard srcOffset + srcWidth <= frame.data.count else { break }
                frame.data.copyBytes(to: dst + dstOffset, from: srcOffset..<(srcOffset + srcWidth))
            }
        }

        // UV plane (half height, full width for interleaved CbCr)
        if let uvDest = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) {
            let uvStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
            let dst = uvDest.assumingMemoryBound(to: UInt8.self)
            let uvHeight = frame.height / 2
            for row in 0..<uvHeight {
                let srcOffset = yPlaneSize + row * srcWidth
                let dstOffset = row * uvStride
                guard srcOffset + srcWidth <= frame.data.count else { break }
                frame.data.copyBytes(to: dst + dstOffset, from: srcOffset..<(srcOffset + srcWidth))
            }
        }

        return buffer
    }

    #if canImport(MetalKit)
    // MARK: - Embedded Metal Shader Source
    // The shader is embedded as a string so the package builds without needing
    // .metal file resource processing in Package.swift.  The standalone
    // DVDShaders.metal file is kept alongside this file for reference and for
    // Xcode-based builds that compile Metal sources directly.
    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexOut {
        float4 position [[position]];
        float2 texCoord;
    };

    vertex VertexOut vertexPassthrough(uint vid [[vertex_id]]) {
        float4 positions[] = {
            float4(-1, -1, 0, 1), float4( 1, -1, 0, 1),
            float4(-1,  1, 0, 1), float4( 1,  1, 0, 1)
        };
        float2 texCoords[] = {
            float2(0, 1), float2(1, 1),
            float2(0, 0), float2(1, 0)
        };
        VertexOut out;
        out.position = positions[vid];
        out.texCoord = texCoords[vid];
        return out;
    }

    fragment float4 fragmentYCbCrToRGB(
        VertexOut in [[stage_in]],
        texture2d<float, access::sample> textureY   [[texture(0)]],
        texture2d<float, access::sample> textureCbCr [[texture(1)]]
    ) {
        constexpr sampler s(filter::linear);
        float y = textureY.sample(s, in.texCoord).r;
        float2 cbcr = textureCbCr.sample(s, in.texCoord).rg;

        // BT.601 video-range matrix (standard for DVD MPEG-2)
        float4x4 ycbcrToRGB = float4x4(
            float4(+1.1644, +1.1644, +1.1644, +0.0),
            float4(+0.0000, -0.3918, +2.0172, +0.0),
            float4(+1.5960, -0.8130, +0.0000, +0.0),
            float4(-0.8708, +0.5296, -1.0811, +1.0)
        );
        return ycbcrToRGB * float4(y, cbcr.x, cbcr.y, 1.0);
    }
    """

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipelineState: MTLRenderPipelineState
    private var textureCache: CVMetalTextureCache?
    public let metalView: MTKView

    @MainActor
    public init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw RendererError.noMetalDevice
        }
        self.device = device
        self.commandQueue = device.makeCommandQueue()!

        let library = try device.makeLibrary(source: Self.shaderSource, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "vertexPassthrough")
        descriptor.fragmentFunction = library.makeFunction(name: "fragmentYCbCrToRGB")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        self.pipelineState = try device.makeRenderPipelineState(descriptor: descriptor)

        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &textureCache)

        metalView = MTKView(frame: .zero, device: device)
        metalView.isPaused = true
        metalView.enableSetNeedsDisplay = false
        metalView.colorPixelFormat = .bgra8Unorm
    }

    @MainActor
    public func render(frame: VideoFrame) throws {
        let pixelBuffer = try Self.createPixelBuffer(from: frame)
        guard let cache = textureCache else { return }

        var yTex: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, cache, pixelBuffer, nil,
            .r8Unorm, frame.width, frame.height, 0, &yTex)

        var uvTex: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, cache, pixelBuffer, nil,
            .rg8Unorm, frame.width / 2, frame.height / 2, 1, &uvTex)

        guard let yTexture = yTex.flatMap(CVMetalTextureGetTexture),
              let uvTexture = uvTex.flatMap(CVMetalTextureGetTexture),
              let metalLayer = metalView.layer as? CAMetalLayer,
              let drawable = metalLayer.nextDrawable() else { return }

        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = drawable.texture
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].storeAction = .store
        rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)

        let cmdBuf = commandQueue.makeCommandBuffer()!
        let encoder = cmdBuf.makeRenderCommandEncoder(descriptor: rpd)!
        encoder.setRenderPipelineState(pipelineState)
        encoder.setFragmentTexture(yTexture, index: 0)
        encoder.setFragmentTexture(uvTexture, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        cmdBuf.present(drawable)
        cmdBuf.commit()
    }
    #endif
}
