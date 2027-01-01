import Foundation
import DVDKit
import os

private let log = Logger(subsystem: "com.dvdplayer", category: "NativeDVDNavigator")

/// Pure-Swift DVD navigator that replaces libdvdnav.
/// Uses DVDKit's virtual machine and VOB reader.
public final class NativeDVDNavigator: PlaybackNavigatorProtocol, @unchecked Sendable {
    private let provider: DVDFileProvider
    private let discInfo: DVDDiscInfo
    private let vm: DVDVirtualMachine
    private let vobReader: VOBReader
    private var lastBlock = Data(count: 2048)
    /// Playback and remote control run on different tasks, so guard the virtual machine.
    private let lock = NSLock()

    /// The VOB set that is loaded.
    private enum VOBSet: Equatable {
        case none
        case discMenu                // VIDEO_TS.VOB
        case vtsMenu(vtsNumber: Int) // VTS_xx_0.VOB
        case title(vtsNumber: Int)   // VTS_xx_1.VOB, VTS_xx_2.VOB, ...
    }
    private var loadedSet: VOBSet = .none
    private var reportedJumpCount = 0

    /// - Parameters:
    ///   - isWidescreen: Shape of the TV. Discs can ask for it to choose a menu.
    ///   - language: Two letters. Discs can ask for it to choose menus, sound and subtitles.
    public init(provider: DVDFileProvider, isWidescreen: Bool = true, language: String = "en") async throws {
        self.provider = provider
        self.discInfo = try await DVDDiscLoader.load(provider: provider)
        log.info("Disc loaded: \(self.discInfo.vmg.titleSearchPointers.count) titles, \(self.discInfo.vtsList.count) title sets")
        self.vm = DVDVirtualMachine(discInfo: discInfo)
        self.vobReader = VOBReader(provider: provider)
        vm.start()
        if isWidescreen { vm.registers.setSPRM(14, value: 0x0C00) }
        let letters = Array(language.lowercased().utf8)
        if letters.count == 2 {
            for register in [0, 16, 18] { vm.registers.setSPRM(register, value: UInt16(letters[0]) << 8 | UInt16(letters[1])) }
        }
    }

    /// Pictures per second, counting both fields: 50 for PAL, 59.94 for NTSC.
    public var refreshRate: Double {
        (discInfo.vtsList.first?.videoAttributes ?? discInfo.vmg.menuVideoAttributes).standard == .pal ? 50 : 60_000 / 1001
    }

    // MARK: - PlaybackNavigatorProtocol

    public func nextEvent() async throws -> DVDNavigationEvent {
        let next: (action: VMStepResult, set: VOBSet)? = lock.withLock {
            if vm.userJumpCount != reportedJumpCount {
                reportedJumpCount = vm.userJumpCount
                return nil
            }
            return (vm.nextAction(), currentSet)
        }
        guard let (action, set) = next else { return .hopChannel }
        switch action {
        case .readSector(let sector, let isVOBUStart):
            try await load(set)
            lastBlock = try await vobReader.readSector(sector)
            guard isVOBUStart else { return .block }
            let nav = NavPack(lastBlock)
            lock.withLock {
                // A button press during the read may have moved playback elsewhere.
                if vm.currentVOBUStart == sector, currentSet == set { vm.didRead(nav) }
            }
            return nav == nil ? .block : .navPacket
        case .stillFrame(let seconds):
            return .stillFrame(seconds: Int(seconds))
        case .cellChange:
            return .cellChange
        case .vtsChange:
            return .vtsChange
        case .stop:
            return .stop
        }
    }

    public func send(_ command: DVDRemoteCommand) async throws {
        lock.withLock {
            switch command {
            case .up: vm.moveHighlight(.up)
            case .down: vm.moveHighlight(.down)
            case .left: vm.moveHighlight(.left)
            case .right: vm.moveHighlight(.right)
            case .select: vm.activateButton()
            case .menu: if !vm.callMenu() { vm.resume() }
            case .resume: vm.resume()
            case .nextChapter: vm.playChapter(vm.chapter + 1)
            case .previousChapter: vm.playChapter(max(1, vm.chapter - 1))
            }
        }
    }

    /// Go up one level: from the film to its menu, and from a menu to the one before it.
    /// Returns false at the top, so the player should close.
    public func goBack() -> Bool { lock.withLock { vm.goBack() } }

    /// Open the disc's own menu. Returns false if it has none.
    public func openDiscMenu() -> Bool { lock.withLock { vm.callMenu() } }

    /// Skip the part of a menu before its buttons. Returns false if there is none.
    public func skipOpening() async throws -> Bool {
        let plan = lock.withLock { () -> (start: UInt32, last: UInt32, set: VOBSet, jumps: Int)? in
            guard vm.isInOpening, let start = vm.currentVOBUStart else { return nil }
            return (start, vm.currentPGC.cellPlaybackTable[vm.currentCellIndex].lastVOBUStartSector, currentSet, vm.userJumpCount)
        }
        guard let plan else { return false }
        let map = switch plan.set {
        case .vtsMenu(let vts): try await VOBFileMap.forVTSMenuVOBs(vtsNumber: vts, provider: provider)
        default: try await VOBFileMap.forMenuVOBs(provider: provider)
        }
        // The buttons may come later in this cell. Start where there is also a picture.
        var sector = plan.start, picture = plan.start, target: UInt32?
        for _ in 0..<1000 {
            guard let place = map.resolve(sector: sector),
                  let nav = NavPack(try await provider.readFile(name: place.filename, offset: place.byteOffset, length: 2048))
            else { break }
            if nav.hasVideo { picture = sector }
            if nav.highlights != nil {
                target = picture
                break
            }
            guard sector < plan.last, let next = nav.nextVOBU else { break }
            sector += UInt32(next)
        }
        return lock.withLock {
            // The buttons may have appeared in the meantime.
            guard vm.userJumpCount == plan.jumps, currentSet == plan.set, vm.isInOpening else { return false }
            vm.skipOpening(to: target)
            return true
        }
    }

    // MARK: - Seeking

    /// Where the place being read is in the film, and how long the film is, in seconds. Nil in menus.
    public var position: (elapsed: Double, duration: Double)? { lock.withLock { vm.titlePosition } }

    /// Seconds at which each chapter starts.
    public var chapterStarts: [Double] { lock.withLock { vm.chapterStarts } }

    /// A place to continue at later. Nil in menus.
    public var bookmark: DVDBookmark? { lock.withLock { vm.bookmark } }

    /// Continue at a bookmark. Returns false if it does not belong to this disc.
    public func open(_ bookmark: DVDBookmark) -> Bool { lock.withLock { vm.open(bookmark) } }

    /// Read the picture on screen again, and go on from there.
    public func replay(at bookmark: DVDBookmark?) { lock.withLock { vm.replay(at: bookmark) } }

    /// Go to a time in the film, in seconds. Returns false if that is not possible here.
    public func seek(to time: Double) async throws -> Bool {
        let plan = lock.withLock { () -> (cell: Int, elapsed: Double, sector: UInt32, first: UInt32, last: UInt32, set: VOBSet, jumps: Int)? in
            guard let target = vm.cell(at: time) else { return nil }
            let cell = vm.currentPGC.cellPlaybackTable[target.index]
            // Start from the current place if it is in the same cell.
            let sector = target.index == vm.currentCellIndex ? vm.currentNav?.sector : nil
            return (target.index, target.elapsed, sector ?? cell.firstVOBUStartSector,
                    cell.firstVOBUStartSector, cell.lastVOBUStartSector,
                    currentSet, vm.userJumpCount)
        }
        guard let plan, case .title(let vts) = plan.set else { return false }
        let map = try await VOBFileMap.forTitleVOBs(vtsNumber: vts, provider: provider)

        // Each navigation pack says where to go for steps of up to two minutes.
        var sector = plan.sector, forwardOnly = false
        for _ in 0..<200 {
            guard let place = map.resolve(sector: sector) else { return false }
            let data = try await provider.readFile(name: place.filename, offset: place.byteOffset, length: 2048)
            guard let nav = NavPack(data) else { return false }
            let missing = plan.elapsed - nav.cellElapsed
            let step: NavPack.SearchOffset?
            if missing < 0, !forwardOnly {
                let back = nav.searchOffsets.filter { $0.seconds < 0 }
                if back.isEmpty, sector != plan.first {
                    sector = plan.first
                    forwardOnly = true
                    continue
                }
                step = back.filter { $0.seconds <= missing }.max { $0.seconds < $1.seconds }
                    ?? back.min { $0.seconds < $1.seconds }
                forwardOnly = step.map { $0.seconds <= missing } ?? true
            } else {
                forwardOnly = true
                let ahead = nav.searchOffsets.filter { $0.seconds > 0 }
                // Some discs leave these empty. Then go one VOBU at a time.
                step = ahead.isEmpty && missing > 0.5 ? nav.nextVOBU.map { .init(seconds: 0, sectors: $0) }
                    : ahead.filter { $0.seconds <= missing }.max { $0.seconds < $1.seconds }
            }
            guard let step, let next = UInt32(exactly: Int(sector) + step.sectors), next <= plan.last else { break }
            sector = next
        }
        return lock.withLock {
            // The viewer went somewhere else in the meantime.
            guard vm.userJumpCount == plan.jumps, currentSet == plan.set,
                  vm.currentPGC.cellPlaybackTable.indices.contains(plan.cell) else { return false }
            vm.seek(cell: plan.cell, sector: sector)
            return true
        }
    }

    public var options: DiscOptions {
        lock.withLock {
            let vts = vm.currentVTSIndex.map { discInfo.vtsList[$0] }
            func item<T>(_ list: [T]?, _ index: Int) -> T? {
                guard let list, list.indices.contains(index) else { return nil }
                return list[index]
            }
            var result = DiscOptions()
            result.isInMenu = vm.isInMenu
            result.hasButtons = vm.highlights != nil
            result.canResume = vm.isInMenu && vm.canResume
            result.isInOpening = vm.isInOpening
            guard vm.domain == .title else { return result }
            result.audioTracks = vm.audioTracks.map { .init(audio: $0, attributes: item(vts?.audioAttributes, $0)) }.numbered()
            result.audioTrack = vm.selectedAudioTrack
            result.subtitleTracks = vm.subtitleTracks.map { .init(subtitles: $0, attributes: item(vts?.subpictureAttributes, $0)) }.numbered()
            result.subtitleTrack = vm.selectedSubtitleTrack
            result.angle = max(1, vm.registers.angle)
            result.angleCount = angleTotal
            result.chapter = vm.chapter
            result.chapterCount = vm.chapterCount
            return result
        }
    }

    public func playChapter(_ number: Int) { lock.withLock { _ = vm.playChapter(number) } }

    public func selectAudioTrack(_ number: Int) { lock.withLock { vm.selectAudioTrack(number) } }

    /// Nil turns subtitles off.
    public func selectSubtitleTrack(_ number: Int?) { lock.withLock { vm.selectSubtitleTrack(number) } }

    /// Play a title directly. Returns false if it does not exist.
    @discardableResult
    public func playTitle(_ number: Int) -> Bool {
        lock.withLock { vm.playTitle(number) }
    }

    public func setAngle(_ angle: Int) async throws {
        lock.withLock { vm.registers.angle = max(1, min(angle, angleTotal)) }
    }

    public func getAngleInfo() async throws -> (current: Int, total: Int) {
        lock.withLock { (max(1, vm.registers.angle), angleTotal) }
    }

    private var angleTotal: Int {
        let titles = discInfo.vmg.titleSearchPointers
        let title = Int(vm.registers.getSPRM(4)) - 1
        return titles.indices.contains(title) ? max(1, Int(titles[title].numberOfAngles)) : 1
    }

    public func lastBlockData() -> Data { lastBlock }

    public func stillSkip() async throws { lock.withLock { vm.skipStill() } }

    public func waitSkip() async throws {}

    public var isInMenu: Bool { lock.withLock { vm.isInMenu } }

    // MARK: - Menus and streams

    public var domain: DVDVirtualMachine.Domain { lock.withLock { vm.domain } }

    /// Buttons on screen now, and the highlighted one starting at 1.
    public var menuState: (highlights: ButtonHighlights, selected: Int)? {
        lock.withLock { vm.highlights.map { ($0, vm.registers.highlightedButton) } }
    }

    /// Physical number of the audio stream to play.
    public var audioStreamNumber: Int? { lock.withLock { vm.audioStreamNumber } }

    /// Substream ID of the audio track to play, or nil if there is none.
    public var audioStreamID: UInt8? {
        lock.withLock {
            guard let number = vm.audioStreamNumber else { return nil }
            let vts = vm.currentVTSIndex.map { discInfo.vtsList[$0] }
            let attributes: [AudioAttributes]
            switch vm.domain {
            case .title: attributes = vts?.audioAttributes ?? []
            case .vtsm: attributes = vts?.menuAudioAttributes ?? []
            case .vmgm, .firstPlay: attributes = discInfo.vmg.menuAudioAttributes
            }
            let coding = attributes.indices.contains(number) ? attributes[number].codingMode : .ac3
            switch coding {
            case .ac3: return 0x80 + UInt8(number)
            case .dts: return 0x88 + UInt8(number)
            case .lpcm: return 0xA0 + UInt8(number)
            case .mpeg1, .mpeg2ext: return 0xC0 + UInt8(number)
            }
        }
    }

    /// Where to find the overlay of the current place on the disc, and its colours.
    public var subpictureStream: SubpictureStream? {
        lock.withLock {
            let vts = vm.currentVTSIndex.map { discInfo.vtsList[$0] }
            let video: VideoAttributes?
            switch vm.domain {
            case .title: video = vts?.videoAttributes
            case .vtsm: video = vts?.menuVideoAttributes
            case .vmgm, .firstPlay: video = discInfo.vmg.menuVideoAttributes
            }
            return vm.subpictureStreamNumber(isWide: video?.aspectRatio == .sixteenByNine).map {
                SubpictureStream(id: 0x20 + UInt8($0), palette: vm.currentPGC.palette, showsAll: vm.showsSubtitles)
            }
        }
    }

    // MARK: - VOB files

    private var currentSet: VOBSet {
        let number = (vm.currentVTSIndex ?? 0) + 1
        switch vm.domain {
        case .firstPlay, .vmgm: return .discMenu
        case .vtsm: return .vtsMenu(vtsNumber: number)
        case .title: return .title(vtsNumber: number)
        }
    }

    private func load(_ set: VOBSet) async throws {
        guard set != loadedSet else { return }
        let map: VOBFileMap
        switch set {
        case .none: return
        case .discMenu: map = try await VOBFileMap.forMenuVOBs(provider: provider)
        case .vtsMenu(let vts): map = try await VOBFileMap.forVTSMenuVOBs(vtsNumber: vts, provider: provider)
        case .title(let vts): map = try await VOBFileMap.forTitleVOBs(vtsNumber: vts, provider: provider)
        }
        await vobReader.setFileMap(map)
        loadedSet = set
    }
}
