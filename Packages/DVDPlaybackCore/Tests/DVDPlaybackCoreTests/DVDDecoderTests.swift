import XCTest
@testable import DVDPlaybackCore

final class DVDDecoderTests: XCTestCase {
    func testVideoFramePropertiesArePopulated() {
        let frame = VideoFrame(width: 720, height: 480,
                               data: Data(count: 720 * 480 * 3 / 2),
                               pts: 90000, isNV12: true)
        XCTAssertEqual(frame.width, 720)
        XCTAssertEqual(frame.height, 480)
        XCTAssertTrue(frame.isNV12)
    }

    func testAudioFramePropertiesArePopulated() {
        let frame = AudioFrame(samples: Data(count: 4096), sampleRate: 48000,
                               channels: 2, pts: 90000)
        XCTAssertEqual(frame.sampleRate, 48000)
        XCTAssertEqual(frame.channels, 2)
    }

    func testDecoderConformsToProtocol() {
        let decoder: any DVDDecoderProtocol = DVDDecoder()
        XCTAssertNotNil(decoder)
    }

    func testDecoderReturnsNilBeforeImplementation() throws {
        let decoder = DVDDecoder()
        let frame = try decoder.decodeVideoPacket(Data(count: 100), pts: 0)
        XCTAssertNil(frame)
    }
}
