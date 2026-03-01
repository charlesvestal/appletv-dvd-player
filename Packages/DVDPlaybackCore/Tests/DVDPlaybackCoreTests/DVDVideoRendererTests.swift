import XCTest
import CoreVideo
@testable import DVDPlaybackCore

final class DVDVideoRendererTests: XCTestCase {
    func testCreatesPixelBufferFromNV12Frame() throws {
        let yPlane = Data(repeating: 0x80, count: 8)   // 4x2 Y
        let uvPlane = Data(repeating: 0x80, count: 4)   // 4x1 UV (half height)
        let frame = VideoFrame(width: 4, height: 2, data: yPlane + uvPlane,
                               pts: 0, isNV12: true)

        let pixelBuffer = try DVDVideoRenderer.createPixelBuffer(from: frame)
        XCTAssertEqual(CVPixelBufferGetWidth(pixelBuffer), 4)
        XCTAssertEqual(CVPixelBufferGetHeight(pixelBuffer), 2)
        XCTAssertEqual(CVPixelBufferGetPixelFormatType(pixelBuffer),
                       kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
    }

    func testPixelBufferHasTwoPlanes() throws {
        let frame = VideoFrame(width: 720, height: 480,
                               data: Data(count: 720 * 480 * 3 / 2),
                               pts: 0, isNV12: true)
        let pixelBuffer = try DVDVideoRenderer.createPixelBuffer(from: frame)
        XCTAssertEqual(CVPixelBufferGetPlaneCount(pixelBuffer), 2)
    }
}
