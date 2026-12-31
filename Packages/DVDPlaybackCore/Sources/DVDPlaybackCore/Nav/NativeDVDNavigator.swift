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
    /// Whether `goBack` opened the menu, and nothing was chosen there yet.
    private var backOpenedMenu = false

    /// - Parameter isWidescreen: Shape of the TV. Discs can ask for it to choose a menu.
    public init(provider: DVDFileProvider, isWidescreen: Bool = true) async throws {
        self.provider = provider
        self.discInfo = try await DVDDiscLoader.load(provider: provider)
        log.info("Disc loaded: \(self.discInfo.vmg.titleSearchPointers.count) titles, \(self.discInfo.vtsList.count) title sets")
        self.vm = DVDVirtualMachine(discInfo: discInfo)
        self.vobReader = VOBReader(provider: provider)
        vm.start()
        if isWidescreen { vm.registers.setSPRM(14, value: 0x0C00) }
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
            case .select:
                backOpenedMenu = false
                vm.activateButton()
            case .menu: if !vm.callMenu() { vm.resume() }
            case .resume: vm.resume()
            case .nextChapter: vm.playChapter(vm.chapter + 1)
            case .previousChapter: vm.playChapter(max(1, vm.chapter - 1))
            }
        }
    }

    /// Go from the film to the disc's menu, and from another menu to the root menu.
    /// Returns false if there is nowhere to go, so the player should close.
    public func goBack() -> Bool {
        lock.withLock {
            // Some root menus are several program chains, so the disc cannot always tell
            // that its root menu is open.
            if vm.isInMenu, backOpenedMenu { return false }
            backOpenedMenu = vm.callMenu()
            return backOpenedMenu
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
