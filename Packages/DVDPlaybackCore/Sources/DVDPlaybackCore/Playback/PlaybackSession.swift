import DVDKit
import Foundation
import os

private let log = Logger(subsystem: "com.dvdplayer", category: "PlaybackSession")

public protocol PlaybackSessionDelegate: AnyObject, Sendable {
    func playbackSessionDidStop(_ session: PlaybackSession) async
}

/// Reads the disc, decodes it and hands the frames to the output in time.
public final class PlaybackSession: @unchecked Sendable {
    private let navigator: any DVDNavigatorProtocol
    private let decoder: any DVDDecoderProtocol
    private let output: any PlaybackOutput
    public weak var delegate: PlaybackSessionDelegate?

    /// How far to decode ahead of the picture.
    /// A disc can store sound up to a second after the picture it belongs to, so this must be longer.
    private static let lead = PlaybackTimeline.second * 3 / 2
    /// How much to decode before the clock starts.
    private static let preroll = PlaybackTimeline.second * 2 / 5

    private struct State {
        var isRunning = false
        var isPaused = false
        /// The command that asked to show the current place again, and whether to pause there.
        var redraw: (command: Int, paused: Bool)?
        /// Goes up with every user command, to end a wait early.
        var commandCount = 0
        /// Times on the clock, and the place in the film that appears then.
        var places: [(time: Int64, place: Place)] = []
        var isStill = false
        /// The clock time up to which everything is queued. Nil until the clock runs.
        var queuedUntil: Int64?
    }

    /// A place in a film, in seconds.
    public struct Place: Sendable, Equatable {
        public var elapsed: Double
        public var duration: Double
        /// To come back here later.
        public var bookmark: DVDBookmark?
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    // Used only by the playback loop.
    private var timeline = PlaybackTimeline()
    private var clockStarted = false
    private var startTime: Int64 = 0
    private var stillStart: Int64?
    private var audioStreamID: UInt8?
    private var subpicture = SubpictureDecoder()
    /// Whether the decoder may hold pictures, and whether the current VOBU has any.
    private var decoderHasVideo = false
    private var vobuHasVideo = false
    private var pictureShown = false
    /// Time of the first picture after a jump. The clock has to get there before it can pause.
    private var firstPicture: Int64?
    /// The picture on screen and those queued after it.
    private var pictures: [(time: Int64, frame: VideoFrame)] = []
    /// The next VOBU belongs to what the overlay shows.
    private var keepsOverlay = false
    private var subpictureStream: SubpictureStream?

    public init(navigator: any DVDNavigatorProtocol, decoder: any DVDDecoderProtocol,
                output: any PlaybackOutput) {
        self.navigator = navigator
        self.decoder = decoder
        self.output = output
    }

    // MARK: - Control

    public func handleRemoteCommand(_ command: DVDRemoteCommand) async throws {
        try await navigator.send(command)
        state.withLock { $0.commandCount += 1 }
    }

    /// Go up one level in the menus. Returns false if the player should close instead.
    public func goBack() -> Bool {
        guard let navigator = navigator as? NativeDVDNavigator, navigator.goBack() else { return false }
        state.withLock { $0.commandCount += 1 }
        return true
    }

    /// Open the disc's own menu. Returns false if it has none.
    public func openDiscMenu() -> Bool {
        guard let navigator = navigator as? NativeDVDNavigator, navigator.openDiscMenu() else { return false }
        state.withLock { $0.commandCount += 1 }
        return true
    }

    /// Skip the part of a menu before its buttons. Returns false if there is none.
    public func skipOpening() async throws -> Bool {
        guard let navigator = navigator as? NativeDVDNavigator, try await navigator.skipOpening() else { return false }
        state.withLock { $0.commandCount += 1 }
        return true
    }

    public func playChapter(_ number: Int) {
        (navigator as? NativeDVDNavigator)?.playChapter(number)
        state.withLock { $0.commandCount += 1 }
    }

    /// Go to a time in the film, in seconds. Returns false if that is not possible here.
    public func seek(to time: Double) async throws -> Bool {
        guard let navigator = navigator as? NativeDVDNavigator, try await navigator.seek(to: time) else { return false }
        state.withLock { $0.commandCount += 1 }
        return true
    }

    /// The place on screen. Nil in menus, and for a moment after a jump.
    public var place: Place? {
        let now = output.time
        return state.withLock { state in
            guard let last = state.places.last(where: { $0.time <= now }) ?? state.places.first else { return nil }
            var place = last.place
            place.elapsed = min(place.duration, place.elapsed + Double(max(0, now - last.time)) / 90_000)
            return place
        }
    }

    /// True while the picture stands still because the disc cannot be read in time.
    public var isWaiting: Bool {
        let now = output.time
        return state.withLock { $0.isRunning && !$0.isPaused && !$0.isStill && ($0.queuedUntil.map { $0 < now } ?? true) }
    }

    public func switchAngle(to angle: Int) async throws {
        try await navigator.setAngle(angle)
    }

    public func getAngleInfo() async throws -> (current: Int, total: Int) {
        try await navigator.getAngleInfo()
    }

    /// Number of the highlighted menu button, or 0 if there is none.
    public var selectedButton: Int {
        (navigator as? any PlaybackNavigatorProtocol)?.menuState?.selected ?? 0
    }

    public var isPaused: Bool { state.withLock { $0.isPaused } }

    public func setPaused(_ paused: Bool) {
        state.withLock {
            $0.isPaused = paused
            $0.redraw?.paused = paused
        }
    }

    /// Show the current place again, after the system dropped the picture.
    public func redraw(paused: Bool) {
        (navigator as? NativeDVDNavigator)?.replay(at: place?.bookmark)
        state.withLock {
            $0.isPaused = paused
            $0.commandCount += 1
            $0.redraw = ($0.commandCount, paused)
        }
    }

    public func stop() {
        state.withLock { $0.isRunning = false }
    }

    // MARK: - Playback loop

    public func start() async throws {
        state.withLock { $0.isRunning = true }
        try output.start()
        defer {
            output.stop()
            decoder.flush()
        }

        while state.withLock({ $0.isRunning }) {
            try Task.checkCancellation()
            let event = try await navigator.nextEvent()
            if case .stillFrame = event {} else {
                stillStart = nil
                state.withLock { $0.isStill = false }
            }

            switch event {
            case .navPacket:
                try await beginVOBU()
            case .block:
                try decodeBlock()
            case .stillFrame(let seconds):
                try await still(seconds: seconds)
            case .hopChannel:
                jump()
            case .vtsChange:
                try drain()
            case .wait:
                try await skipWait()
            case .stop:
                try drain()
                startClock()
                try await wait(until: timeline.end)
                guard state.withLock({ $0.isRunning }) else { return }
                stop()
                await delegate?.playbackSessionDidStop(self)
            case .nop, .cellChange, .highlight, .spuStreamChange, .audioStreamChange, .spuClutChange:
                break
            }
        }
    }

    /// The user jumped somewhere. Drop what is queued so the new place appears at once.
    private func jump() {
        // The disc may not send the subtitles or the button shapes on screen again.
        let redraw = state.withLock { state in
            defer { state.redraw = nil }
            return state.redraw.flatMap { $0.command == state.commandCount ? $0 : nil }
        }
        keepsOverlay = redraw != nil
        decoder.flush()
        decoderHasVideo = false
        pictureShown = false
        firstPicture = nil
        subpicture.reset()
        startTime = output.time
        let picture = redraw == nil ? nil : pictures.last { $0.time <= startTime }?.frame
        pictures = []
        output.flush(at: startTime, keepsOverlay: keepsOverlay)
        timeline = PlaybackTimeline(start: startTime)
        clockStarted = false
        // The disc may hold a picture from long before this place.
        if let picture { enqueue(picture, at: startTime - 1) }
        state.withLock {
            $0.isPaused = redraw?.paused ?? false
            $0.places = []
            $0.queuedUntil = nil
        }
    }

    private func startClock() {
        guard !clockStarted else { return }
        clockStarted = true
        state.withLock { $0.queuedUntil = timeline.end }
        output.setRunning(true)
    }

    private func beginVOBU() async throws {
        // A menu can be one picture followed by VOBUs without video. The decoder keeps the last
        // picture until the next one comes, so ask for it.
        if decoderHasVideo, !vobuHasVideo {
            show(try decoder.finishVideo())
            decoderHasVideo = false
        }
        vobuHasVideo = false
        guard let nav = lastBlock().flatMap(NavPack.init) else { return }
        let start = timeline.beginVOBU(start: nav.startPTS, stop: nav.endPTS,
                                       now: clockStarted ? output.time : nil)
        let position = (navigator as? NativeDVDNavigator).flatMap { navigator in
            navigator.position.map { Place(elapsed: $0.elapsed, duration: $0.duration, bookmark: navigator.bookmark) }
        }
        let now = output.time
        state.withLock {
            // Keep the one on screen and those after it.
            if let current = $0.places.lastIndex(where: { $0.time <= now }) { $0.places.removeFirst(current) }
            if let position { $0.places.append((start, position)) } else { $0.places = [] }
            if clockStarted { $0.queuedUntil = timeline.end }
        }
        if timeline.didRestart {
            // Another recording: what the overlay showed does not belong to it.
            subpicture.reset()
            if !keepsOverlay { output.enqueue(.subpicture(nil, palette: []), at: start) }
        }
        keepsOverlay = false
        // Buttons can appear later than the VOBU that announces them.
        var highlightTime = start
        if let highlights = nav.highlights, highlights.isNew, let time = timeline.map(Int64(highlights.startPTS)),
           time > start, time < timeline.end { highlightTime = time }
        output.enqueue(.highlights(nav.highlights), at: highlightTime)
        output.enqueue(.menu(nav.highlights != nil || (navigator as? NativeDVDNavigator)?.isInMenu == true), at: start)

        // Wait for the first picture, but not forever if it is damaged.
        let queued = start - startTime
        if queued >= Self.preroll, pictureShown || !decoderHasVideo || queued >= Self.lead * 2 { startClock() }
        if clockStarted { try await wait(until: start - Self.lead) }
    }

    /// Wait for the clock. Ends early on a user command or stop.
    private func wait(until time: Int64) async throws {
        let commands = state.withLock { $0.commandCount }
        while true {
            let (state, now) = (state.withLock { $0 }, output.time)
            let runs = !state.isPaused || now < (firstPicture ?? now)
            if output.isRunning != runs { output.setRunning(runs) }
            guard state.isRunning, state.commandCount == commands, now < time else { return }
            // Look often enough to react to the remote quickly.
            try await Task.sleep(for: .milliseconds(min(20, max(1, (time - now) / 90))))
        }
    }

    /// The navigator repeats this event until the still ends.
    private func still(seconds: Int) async throws {
        if stillStart == nil {
            try drain()
            startClock()
            stillStart = max(timeline.end, output.time)
            state.withLock { $0.isStill = true }
        }
        // 255 means wait for the user.
        let end = seconds == 0xFF ? Int64.max : stillStart! + Int64(seconds) * PlaybackTimeline.second
        try await wait(until: min(end, output.time + PlaybackTimeline.second / 50))
        if output.time >= end {
            stillStart = nil
            try await skipStill()
        }
    }

    // MARK: - Decoding

    private func decodeBlock() throws {
        guard let sector = lastBlock() else { return }

        if let navigator = navigator as? any PlaybackNavigatorProtocol {
            let id = navigator.audioStreamID ?? 0
            if let old = audioStreamID, old != id {
                timeline.resetAudio()
            }
            if audioStreamID != id { try decoder.startAudio(AudioCodec(streamID: id)) }
            audioStreamID = id
            let stream = navigator.subpictureStream
            if stream?.id != subpictureStream?.id { subpicture.reset() }
            subpictureStream = stream
        }
        let packet = PESDemuxer.demux(sector: sector, audioStreamID: audioStreamID ?? 0x80,
                                      subpictureStreamID: subpictureStream?.id)
        if let data = packet.videoData {
            decoderHasVideo = true
            vobuHasVideo = true
            show(try decoder.decodeVideo(data, pts: timeline.map(packet.videoPTS)))
        }
        if let data = packet.audioData {
            play(try decoder.decodeAudio(data, pts: timeline.map(packet.audioPTS)))
        }
        if let data = packet.subpictureData, let stream = subpictureStream,
           let unit = subpicture.decode(data, pts: timeline.map(packet.subpicturePTS)) {
            for event in unit.events {
                let picture = event.subpicture.flatMap { stream.showsAll || $0.isForced ? $0 : nil }
                output.enqueue(.subpicture(picture, palette: stream.palette), at: unit.pts + event.delay)
            }
        }
    }

    /// Output the frames the decoder still holds, so the last picture before a still appears.
    private func drain() throws {
        let frames = try decoder.finish()
        decoderHasVideo = false
        show(frames.video)
        play(frames.audio)
    }

    private func show(_ frames: [VideoFrame]) {
        for frame in frames {
            if let time = timeline.time(of: frame) { enqueue(frame, at: time) }
            pictureShown = true
        }
    }

    private func enqueue(_ frame: VideoFrame, at time: Int64) {
        output.enqueue(frame, at: time)
        if firstPicture == nil { firstPicture = time }
        let now = output.time
        if let current = pictures.lastIndex(where: { $0.time <= now }) { pictures.removeFirst(current) }
        pictures.append((time, frame))
    }

    private func play(_ frames: [AudioFrame]) {
        for frame in frames {
            if let time = timeline.time(of: frame) { output.enqueue(frame, at: time) }
        }
    }

    // MARK: - Navigator

    private func lastBlock() -> Data? {
        if let navigator = navigator as? any PlaybackNavigatorProtocol { return navigator.lastBlockData() }
        return nil
    }

    private func skipStill() async throws {
        if let navigator = navigator as? any PlaybackNavigatorProtocol { return try await navigator.stillSkip() }
    }

    private func skipWait() async throws {
        if let navigator = navigator as? any PlaybackNavigatorProtocol { return try await navigator.waitSkip() }
    }
}
