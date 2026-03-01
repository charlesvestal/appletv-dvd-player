import Foundation
import os

public protocol PlaybackSessionDelegate: AnyObject, Sendable {
    func playbackSession(_ session: PlaybackSession, didDecodeVideoFrame frame: VideoFrame) async
    func playbackSessionDidStop(_ session: PlaybackSession) async
    func playbackSessionDidEnterMenu(_ session: PlaybackSession) async
}

public final class PlaybackSession: @unchecked Sendable {
    private let navigator: any DVDNavigatorProtocol
    private let decoder: any DVDDecoderProtocol
    private let audioOutput: any AudioOutputProtocol
    public weak var delegate: PlaybackSessionDelegate?

    private let _isRunning = OSAllocatedUnfairLock(initialState: false)

    public init(navigator: any DVDNavigatorProtocol, decoder: any DVDDecoderProtocol,
                audioOutput: any AudioOutputProtocol) {
        self.navigator = navigator
        self.decoder = decoder
        self.audioOutput = audioOutput
    }

    public func handleRemoteCommand(_ command: DVDRemoteCommand) async throws {
        try await navigator.send(command)
    }

    public func switchAngle(to angle: Int) async throws {
        try await navigator.setAngle(angle)
    }

    public func getAngleInfo() async throws -> (current: Int, total: Int) {
        try await navigator.getAngleInfo()
    }

    public func start() async throws {
        _isRunning.withLock { $0 = true }

        try audioOutput.start()

        while _isRunning.withLock({ $0 }) {
            let event = try await navigator.nextEvent()

            switch event {
            case .block:
                try await processBlock()

            case .stillFrame(let seconds):
                if seconds == 0xFF {
                    // Infinite still — wait for user input
                } else if seconds > 0 {
                    try await Task.sleep(for: .seconds(seconds))
                }
                #if HAS_DVD_BRIDGES
                if let liveNav = navigator as? LiveDVDNavigator {
                    try liveNav.stillSkip()
                }
                #endif

            case .wait:
                #if HAS_DVD_BRIDGES
                if let liveNav = navigator as? LiveDVDNavigator {
                    try liveNav.waitSkip()
                }
                #endif

            case .stop:
                await delegate?.playbackSessionDidStop(self)
                stop()

            case .vtsChange, .cellChange:
                #if HAS_DVD_BRIDGES
                if let liveNav = navigator as? LiveDVDNavigator, liveNav.isInMenu {
                    await delegate?.playbackSessionDidEnterMenu(self)
                }
                #endif

            case .nop, .navPacket, .highlight, .spuStreamChange,
                 .audioStreamChange, .spuClutChange, .hopChannel:
                break
            }
        }

        audioOutput.stop()
    }

    public func stop() {
        _isRunning.withLock { $0 = false }
        decoder.flush()
    }

    private func processBlock() async throws {
        #if HAS_DVD_BRIDGES
        guard let liveNav = navigator as? LiveDVDNavigator else { return }
        let blockData = liveNav.lastBlockData()

        if let videoFrame = try decoder.decodeVideoPacket(blockData, pts: 0) {
            await delegate?.playbackSession(self, didDecodeVideoFrame: videoFrame)
        }

        if let audioFrame = try decoder.decodeAudioPacket(blockData, pts: 0) {
            audioOutput.enqueue(audioFrame)
        }
        #endif
    }
}
