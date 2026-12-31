import Foundation
import os

private let log = Logger(subsystem: "com.dvdplayer", category: "PlaybackSession")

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
            try Task.checkCancellation()
            let event = try await navigator.nextEvent()
            if case .stillFrame = event {} else { stillStart = nil }

            switch event {
            case .block:
                try await processBlock()

            case .stillFrame(let seconds):
                // The navigator repeats this event until the still ends.
                if stillStart == nil {
                    stillStart = .now
                    try await showBufferedFrames()
                }
                // 255 means wait for the user.
                if seconds != 0xFF, let start = stillStart, start.duration(to: .now) >= .seconds(seconds) {
                    stillStart = nil
                    try await skipStill()
                } else {
                    try await Task.sleep(for: .milliseconds(20))
                }

            case .wait:
                try await skipWait()

            case .stop:
                await delegate?.playbackSessionDidStop(self)
                stop()

            case .vtsChange:
                try await showBufferedFrames()
                await checkMenuState()

            case .cellChange:
                await checkMenuState()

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

    private var stillStart: ContinuousClock.Instant?

    /// Output the frames the decoder still holds, so the last picture of a menu appears.
    private func showBufferedFrames() async throws {
        let frames = try decoder.finish()
        for frame in frames.video { await delegate?.playbackSession(self, didDecodeVideoFrame: frame) }
        for frame in frames.audio { audioOutput.enqueue(frame) }
    }

    private var blockCount = 0
    private var demuxVideoCount = 0
    private var demuxAudioCount = 0
    private var decodedVideoCount = 0
    private var decodedAudioCount = 0

    private func processBlock() async throws {
        let blockData: Data? = getBlockData()
        guard let blockData else { return }

        blockCount += 1

        // Demux MPEG-2 PS pack → extract video/audio elementary stream data
        let audioStreamID = (navigator as? any PlaybackNavigatorProtocol).map { $0.audioStreamID ?? 0 }
        let demuxed = PESDemuxer.demux(sector: blockData, audioStreamID: audioStreamID ?? 0x80)

        if let videoES = demuxed.videoData {
            demuxVideoCount += 1
            for videoFrame in try decoder.decodeVideo(videoES, pts: demuxed.videoPTS) {
                decodedVideoCount += 1
                if decodedVideoCount <= 5 {
                    log.info("Decoded video frame #\(self.decodedVideoCount): \(videoFrame.width)x\(videoFrame.height), \(videoFrame.data.count) bytes, after \(self.blockCount) blocks")
                }
                await delegate?.playbackSession(self, didDecodeVideoFrame: videoFrame)
            }
        }

        if let audioES = demuxed.audioData {
            demuxAudioCount += 1
            for audioFrame in try decoder.decodeAudio(audioES, pts: demuxed.audioPTS) {
                decodedAudioCount += 1
                audioOutput.enqueue(audioFrame)
            }
        }

        if blockCount % 500 == 0 {
            log.info("Block stats: \(self.blockCount) blocks, demuxed \(self.demuxVideoCount) video / \(self.demuxAudioCount) audio, decoded \(self.decodedVideoCount) video / \(self.decodedAudioCount) audio frames")
        }
    }

    private func getBlockData() -> Data? {
        if let playbackNav = navigator as? any PlaybackNavigatorProtocol {
            return playbackNav.lastBlockData()
        }
        #if HAS_DVD_BRIDGES
        if let liveNav = navigator as? LiveDVDNavigator {
            return liveNav.lastBlockData()
        }
        #endif
        return nil
    }

    private func skipStill() async throws {
        if let playbackNav = navigator as? any PlaybackNavigatorProtocol {
            try await playbackNav.stillSkip()
            return
        }
        #if HAS_DVD_BRIDGES
        if let liveNav = navigator as? LiveDVDNavigator {
            try liveNav.stillSkip()
        }
        #endif
    }

    private func skipWait() async throws {
        if let playbackNav = navigator as? any PlaybackNavigatorProtocol {
            try await playbackNav.waitSkip()
            return
        }
        #if HAS_DVD_BRIDGES
        if let liveNav = navigator as? LiveDVDNavigator {
            try liveNav.waitSkip()
        }
        #endif
    }

    private func checkMenuState() async {
        if let playbackNav = navigator as? any PlaybackNavigatorProtocol, playbackNav.isInMenu {
            await delegate?.playbackSessionDidEnterMenu(self)
            return
        }
        #if HAS_DVD_BRIDGES
        if let liveNav = navigator as? LiveDVDNavigator, liveNav.isInMenu {
            await delegate?.playbackSessionDidEnterMenu(self)
        }
        #endif
    }
}
