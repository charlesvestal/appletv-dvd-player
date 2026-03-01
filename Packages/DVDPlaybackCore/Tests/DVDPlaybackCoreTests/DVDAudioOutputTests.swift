import XCTest
@testable import DVDPlaybackCore

final class DVDAudioOutputTests: XCTestCase {
    func testAcceptsAudioFrame() {
        let output = MockAudioOutput()
        let frame = AudioFrame(samples: Data(count: 4096), sampleRate: 48000,
                               channels: 2, pts: 90000)
        output.enqueue(frame)
        XCTAssertEqual(output.queuedFrameCount, 1)
    }

    func testDropsFramesWhenQueueFull() {
        let output = MockAudioOutput(maxQueueSize: 2)
        for i in 0..<5 {
            output.enqueue(AudioFrame(samples: Data(count: 1024), sampleRate: 48000,
                                      channels: 2, pts: Int64(i * 90000)))
        }
        XCTAssertEqual(output.queuedFrameCount, 2)
    }

    func testProtocolConformance() {
        let output: any AudioOutputProtocol = DVDAudioOutput()
        XCTAssertEqual(output.queuedFrameCount, 0)
    }

    func testDVDAudioOutputEnqueuesFrames() {
        let output = DVDAudioOutput(maxQueueSize: 5)
        output.enqueue(AudioFrame(samples: Data(count: 1024), sampleRate: 48000, channels: 2, pts: 0))
        output.enqueue(AudioFrame(samples: Data(count: 1024), sampleRate: 48000, channels: 2, pts: 1))
        XCTAssertEqual(output.queuedFrameCount, 2)
    }

    func testDVDAudioOutputDropsOldFramesWhenFull() {
        let output = DVDAudioOutput(maxQueueSize: 3)
        for i in 0..<10 {
            output.enqueue(AudioFrame(samples: Data(count: 512), sampleRate: 48000,
                                      channels: 2, pts: Int64(i)))
        }
        XCTAssertEqual(output.queuedFrameCount, 3)
    }
}

final class MockAudioOutput: AudioOutputProtocol, @unchecked Sendable {
    private var queue: [AudioFrame] = []
    private let maxQueueSize: Int

    var queuedFrameCount: Int { queue.count }

    init(maxQueueSize: Int = 30) { self.maxQueueSize = maxQueueSize }

    func enqueue(_ frame: AudioFrame) {
        if queue.count >= maxQueueSize { queue.removeFirst() }
        queue.append(frame)
    }
    func start() throws {}
    func stop() {}
}
