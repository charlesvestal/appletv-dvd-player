import Foundation
import AVFoundation

public protocol AudioOutputProtocol: Sendable {
    func enqueue(_ frame: AudioFrame)
    var queuedFrameCount: Int { get }
    func start() throws
    func stop()
}

public final class DVDAudioOutput: AudioOutputProtocol, @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private var queue: [AudioFrame] = []
    private let maxQueueSize: Int
    private let lock = NSLock()

    public var queuedFrameCount: Int {
        lock.lock(); defer { lock.unlock() }
        return queue.count
    }

    public init(maxQueueSize: Int = 30) {
        self.maxQueueSize = maxQueueSize
        engine.attach(playerNode)
    }

    public func enqueue(_ frame: AudioFrame) {
        lock.lock(); defer { lock.unlock() }
        if queue.count >= maxQueueSize { queue.removeFirst() }
        queue.append(frame)
    }

    public func start() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        engine.connect(playerNode, to: engine.mainMixerNode, format: format)
        try engine.start()
        playerNode.play()
    }

    public func stop() {
        playerNode.stop()
        engine.stop()
    }

    private func dequeue() -> AudioFrame? {
        lock.lock(); defer { lock.unlock() }
        return queue.isEmpty ? nil : queue.removeFirst()
    }
}
