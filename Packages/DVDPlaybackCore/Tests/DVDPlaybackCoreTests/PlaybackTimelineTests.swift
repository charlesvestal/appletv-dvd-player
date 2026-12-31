import XCTest
@testable import DVDPlaybackCore

final class PlaybackTimelineTests: XCTestCase {
    private let frame = VideoFrame(width: 2, height: 2, data: Data(count: 6), pts: nil, duration: 3600)

    func testContinuousAcrossTimestampReset() {
        var timeline = PlaybackTimeline()
        XCTAssertEqual(timeline.beginVOBU(start: 27_000, stop: 72_000, now: nil), 0)
        XCTAssertEqual(timeline.beginVOBU(start: 72_000, stop: 117_000, now: nil), 45_000)
        XCTAssertEqual(timeline.beginVOBU(start: 9_000, stop: 54_000, now: nil), 90_000)
        XCTAssertEqual(timeline.map(9_000), 90_000)
        XCTAssertEqual(timeline.end, 135_000)
    }

    func testMovesForwardWhenReadingIsLate() {
        var timeline = PlaybackTimeline()
        _ = timeline.beginVOBU(start: 0, stop: 45_000, now: nil)
        XCTAssertEqual(timeline.beginVOBU(start: 45_000, stop: 90_000, now: 200_000), 218_000)
    }

    func testFramesWithoutTimestampFollowThePreviousOne() {
        var timeline = PlaybackTimeline()
        XCTAssertNil(timeline.time(of: frame))
        let stamped = VideoFrame(width: 2, height: 2, data: Data(count: 6), pts: 1000, duration: 3600)
        XCTAssertEqual(timeline.time(of: stamped), 1000)
        XCTAssertEqual(timeline.time(of: frame), 4600)
    }

    func testAudioHasNoGapsFromRounding() {
        func audio(_ pts: Int64) -> AudioFrame {
            AudioFrame(samples: Data(count: 1536 * 8), sampleRate: 48000, channels: 2, pts: pts)
        }
        var timeline = PlaybackTimeline()
        XCTAssertEqual(timeline.time(of: audio(0)), 0)
        XCTAssertEqual(timeline.time(of: audio(2881)), 2880)
        XCTAssertEqual(timeline.time(of: audio(90_000)), 90_000, "a real gap stays")
    }
}
