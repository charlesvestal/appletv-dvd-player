import Foundation
import os

private let log = Logger(subsystem: "com.dvdplayer", category: "DVDVM")

/// What the caller must do next.
public enum VMStepResult: Sendable, Equatable {
    /// Read a sector, counted from the start of the current VOB set. When `isVOBUStart`
    /// is true, pass the parsed navigation pack to `didRead(_:)` before the next step.
    case readSector(UInt32, isVOBUStart: Bool)
    /// Hold the picture. Call `skipStill()` when the time is up. 255 means until the user acts.
    case stillFrame(seconds: UInt8)
    case cellChange
    /// The domain or title set changed, so a different VOB set applies.
    case vtsChange
    case stop
}

/// DVD navigation state machine: runs program chains, menus and commands, and decides
/// which sector to read next.
public final class DVDVirtualMachine: @unchecked Sendable {

    public enum Domain: Sendable, Equatable {
        case firstPlay, vmgm, vtsm, title
    }

    public enum NavDirection: Sendable { case up, down, left, right }

    private enum Phase: Equatable {
        case preCommands, cell, cellStill, pgcStill, postCommands, stopped
    }

    private struct VOBU {
        var start: UInt32
        /// Next sector to read.
        var position: UInt32
        var end: UInt32
        var nav: NavPack?
    }

    private struct ResumePoint {
        var vtsIndex: Int
        var pgcIndex: Int
        var cellIndex: Int
        /// VOBU to continue at, or nil for the start of the cell.
        var sector: UInt32?
        /// Set when a post-command made the call: continue with this command.
        var postCommand: Int?
        /// SPRM 4-8.
        var registers: [UInt16]
        /// The viewer left the film. Otherwise the disc did, often after a logo.
        var isByViewer = false
    }

    /// A menu that Back can return to.
    private struct MenuPlace {
        var domain: Domain
        var vtsIndex: Int?
        var pgcIndex: Int
        var cellIndex: Int
        /// Tell menus apart, because one menu can be several program chains.
        var buttons: [DVDButton]
        var registers: DVDRegisters
        /// Registers when the menu appeared, to see what the user changed there.
        var firstRegisters: DVDRegisters

        /// The buttons are in the same places, as on the pages of one menu.
        func looksLike(_ other: MenuPlace) -> Bool {
            domain == other.domain && vtsIndex == other.vtsIndex && buttons.count == other.buttons.count
                && zip(buttons, other.buttons).allSatisfy {
                    abs($0.xStart - $1.xStart) < 8 && abs($0.yStart - $1.yStart) < 8
                        && abs($0.xEnd - $1.xEnd) < 8 && abs($0.yEnd - $1.yEnd) < 8
                }
        }
        /// The buttons also do the same.
        func isSameMenu(as other: MenuPlace) -> Bool {
            looksLike(other) && (isSamePlace(as: other) || zip(buttons, other.buttons).allSatisfy { $0.command == $1.command })
        }
        func isSamePlace(as other: MenuPlace) -> Bool {
            domain == other.domain && vtsIndex == other.vtsIndex
                && pgcIndex == other.pgcIndex && cellIndex == other.cellIndex
        }
    }

    // MARK: - State

    public let discInfo: DVDDiscInfo
    public var registers = DVDRegisters()
    public private(set) var domain: Domain = .firstPlay
    /// Current title set, starting at 0. Nil in the first play and disc menu domains.
    public private(set) var currentVTSIndex: Int?
    public private(set) var currentPGC: ProgramChain
    public private(set) var currentPGCIndex = 0
    public private(set) var currentCellIndex = 0
    private var phase: Phase = .preCommands
    private var commandIndex = 0
    private var startCellIndex = 0
    /// Set while a title chosen by the user starts. Some discs answer that with a jump
    /// back to a menu, which is ignored.
    private var ignoresPreCommandJumps = false
    private var vobu: VOBU?
    /// The VOBU before the current one in this cell. Reading runs ahead of the picture,
    /// so this is where a title resumes after a menu.
    private var previousVOBU: UInt32?
    /// The last VOBU of this cell with a picture. A menu can hold that picture for a long time.
    private var pictureVOBU: UInt32?
    private var resumePoint: ResumePoint?
    /// The menu on screen, or the last one before a film.
    private var menu: MenuPlace?
    /// Menus above the current place, the highest first.
    private var menusAbove: [MenuPlace] = []
    /// The menu where the user pressed a button, until the result appears.
    private var pressedMenu: MenuPlace?
    /// The first menu that the disc showed by itself.
    private var topMenu: MenuPlace?
    /// True if the menu was opened with `callMenu`, so nothing is known about what is above it.
    private var menuWasCalled = false
    /// Called, but not on screen yet. Some discs play their logos first.
    private var awaitsCalledMenu = false
    /// Keep the highlight when a menu returns, even if the disc asks for a certain button.
    private var keepsHighlight = false
    /// Goes up when a user command moves playback to another place.
    public private(set) var userJumpCount = 0
    private var reportedVOBSet: (Domain, Int?) = (.firstPlay, nil)

    /// Commands to run without reading anything before giving up on a disc.
    private static let commandLimit = 100_000

    public init(discInfo: DVDDiscInfo) {
        self.discInfo = discInfo
        currentPGC = discInfo.vmg.firstPlayPGC
    }

    /// Start at the First Play program chain.
    public func start() {
        registers = DVDRegisters()
        resumePoint = nil
        menu = nil
        menusAbove = []
        pressedMenu = nil
        topMenu = nil
        menuWasCalled = false
        awaitsCalledMenu = false
        enter(.firstPlay, vts: nil, pgc: discInfo.vmg.firstPlayPGC, index: 0)
    }

    public var isInMenu: Bool { domain == .vmgm || domain == .vtsm }
    public var isStopped: Bool { phase == .stopped }
    public var highlights: ButtonHighlights? { vobu?.nav?.highlights }
    /// True if the viewer left a film to open this menu.
    public var canResume: Bool { resumePoint?.isByViewer == true }
    /// True while a menu plays a part without buttons.
    public var isInOpening: Bool {
        guard isInMenu, let nav = vobu?.nav, nav.highlights == nil else { return false }
        return phase == .cell || phase == .cellStill || phase == .pgcStill
    }
    /// Navigation pack of the VOBU being read.
    public var currentNav: NavPack? { vobu?.nav }
    /// VOBU being read.
    public var currentVOBUStart: UInt32? { vobu?.start }

    // MARK: - Step

    public func nextAction() -> VMStepResult {
        for _ in 0..<Self.commandLimit {
            if let result = step() { return result }
        }
        log.error("Commands never reach a cell. Stopping.")
        phase = .stopped
        return .stop
    }

    /// Advance once. Nil means there is nothing to report yet.
    private func step() -> VMStepResult? {
        switch phase {
        case .stopped:
            return .stop

        case .preCommands:
            guard runNextCommand(of: currentPGC.preCommands) else { return nil }
            if currentPGC.cellPlaybackTable.isEmpty {
                enterPostCommands()
                return nil
            }
            playCell(startCellIndex)
            return .cellChange

        case .cell:
            if reportedVOBSet != (domain, currentVTSIndex) {
                reportedVOBSet = (domain, currentVTSIndex)
                return .vtsChange
            }
            return readNext()

        case .cellStill:
            return .stillFrame(seconds: currentPGC.cellPlaybackTable[currentCellIndex].stillTime)

        case .pgcStill:
            return .stillFrame(seconds: currentPGC.stillTime)

        case .postCommands:
            guard runNextCommand(of: currentPGC.postCommands) else { return nil }
            if !startPGC(number: Int(currentPGC.nextPGCNumber)) { phase = .stopped }
            return nil
        }
    }

    /// Run one command of a pre or post list. Returns true when the list has ended.
    private func runNextCommand(of commands: [DVDCommand]) -> Bool {
        guard commands.indices.contains(commandIndex) else { return true }
        let command = commands[commandIndex]
        commandIndex += 1
        switch DVDCommandExecutor.execute(command, registers: &registers) {
        case .none:
            break
        case .goto(let line):
            commandIndex = max(0, line - 1)
        case .break:
            commandIndex = commands.count
        case _ where phase == .preCommands && ignoresPreCommandJumps:
            commandIndex = commands.count
        case let action:
            perform(action)
        }
        return false
    }

    // MARK: - Reading a cell

    private func playCell(_ index: Int) {
        let cells = currentPGC.cellPlaybackTable
        guard cells.indices.contains(index) else {
            enterPostCommands()
            return
        }
        currentCellIndex = index
        if cells[index].blockType == .angle, cells[index].blockMode == .firstCell {
            currentCellIndex = angleCell(registers.angle) ?? index
        }
        phase = .cell
        previousVOBU = nil
        pictureVOBU = nil
        beginVOBU(cells[currentCellIndex].firstVOBUStartSector)
        updateChapter()
    }

    private func beginVOBU(_ sector: UInt32) {
        vobu = VOBU(start: sector, position: sector, end: sector, nav: nil)
    }

    private func readNext() -> VMStepResult? {
        guard let current = vobu else {
            finishCell()
            return nil
        }
        if current.position <= current.end {
            vobu?.position += 1
            return .readSector(current.position, isVOBUStart: current.position == current.start)
        }
        return advanceVOBU(current)
    }

    /// Give the machine the navigation pack that starts the current VOBU, or nil if the
    /// sector was not one.
    public func didRead(_ nav: NavPack?) {
        guard let nav, let current = vobu else { return }
        vobu?.nav = nav
        vobu?.end = current.start + nav.remainingSectors
        if nav.hasVideo { pictureVOBU = current.start }

        if domain == .title, let pressed = pressedMenu {
            menusAbove.append(pressed)
            pressedMenu = nil
        }
        guard let highlights = nav.highlights else { return }
        defer { if isInMenu { menuAppeared(highlights) } }
        if highlights.isNew, highlights.forcedSelect > 0, !keepsHighlight {
            registers.highlightedButton = highlights.forcedSelect
        }
        if registers.highlightedButton > highlights.buttons.count {
            registers.highlightedButton = highlights.buttons.count
        } else if registers.highlightedButton == 0 {
            registers.highlightedButton = 1
        }
        keepsHighlight = false
    }

    private func advanceVOBU(_ current: VOBU) -> VMStepResult? {
        let cell = currentPGC.cellPlaybackTable[currentCellIndex]
        guard let nav = current.nav else {
            // Not a navigation pack: search forward for the next one.
            if current.start >= cell.lastVOBUEndSector { finishCell() } else { beginVOBU(current.start + 1) }
            return nil
        }

        // Change angle
        if cell.blockType == .angle, let target = angleCell(registers.angle), target != currentCellIndex {
            let offsets = cell.seamlessAngle
                ? (nav.isInterleavedUnitEnd ? nav.seamlessAngles : []) : nav.nonSeamlessAngles
            let index = registers.angle - 1
            if offsets.indices.contains(index), let offset = offsets[index],
               let sector = UInt32(exactly: Int(current.start) + offset) {
                currentCellIndex = target
                pictureVOBU = nil
                beginVOBU(sector)
                return .cellChange
            }
        }

        if current.start >= cell.lastVOBUStartSector {
            finishCell()
        } else if let next = nav.nextVOBU {
            previousVOBU = current.start
            beginVOBU(current.start + UInt32(next))
        } else {
            finishCell()
        }
        return nil
    }

    /// Index of the cell for an angle in the current angle block.
    private func angleCell(_ angle: Int) -> Int? {
        let cells = currentPGC.cellPlaybackTable
        guard cells.indices.contains(currentCellIndex), cells[currentCellIndex].blockType == .angle else { return nil }
        guard let first = cells[...currentCellIndex].lastIndex(where: { $0.blockMode == .firstCell }) else { return nil }
        let index = first + angle - 1
        guard angle >= 1, index < cells.count, cells[index].blockType == .angle,
              !cells[(first + 1)...].prefix(angle - 1).contains(where: { $0.blockMode == .firstCell })
        else { return nil }
        return index
    }

    /// The number of angles at the current position. 1 outside an angle block.
    public var angleCount: Int {
        var count = 1
        while angleCell(count + 1) != nil { count += 1 }
        return count
    }

    private func finishCell() {
        if currentPGC.cellPlaybackTable[currentCellIndex].stillTime > 0 {
            phase = .cellStill
        } else {
            completeCell()
        }
    }

    /// Run the cell command, then go to the next cell.
    private func completeCell() {
        let number = Int(currentPGC.cellPlaybackTable[currentCellIndex].commandNumber)
        if currentPGC.cellCommands.indices.contains(number - 1) {
            let action = DVDCommandExecutor.execute(currentPGC.cellCommands[number - 1], registers: &registers)
            if perform(action) { return }
        }
        if let next = cellAfterBlock() {
            playCell(next)
        } else if currentPGC.stillTime > 0 {
            phase = .pgcStill
        } else {
            enterPostCommands()
        }
    }

    /// The cell after the current one, passing over the other angles of its block.
    private func cellAfterBlock() -> Int? {
        let cells = currentPGC.cellPlaybackTable
        var index = currentCellIndex
        if cells[index].blockMode != .notInBlock {
            while index < cells.count, cells[index].blockMode != .lastCell { index += 1 }
        }
        return index + 1 < cells.count ? index + 1 : nil
    }

    private func enterPostCommands(at index: Int = 0) {
        phase = .postCommands
        commandIndex = index
        vobu = nil
    }

    /// End the current still.
    public func skipStill() {
        switch phase {
        case .cellStill: completeCell()
        case .pgcStill: enterPostCommands()
        default: break
        }
    }

    // MARK: - User input

    /// Move the highlight. Activates the new button if the disc asks for that.
    public func moveHighlight(_ direction: NavDirection) {
        guard let buttons = highlights?.buttons, let button = highlightedButton else { return }
        let target: Int
        switch direction {
        case .up: target = button.up
        case .down: target = button.down
        case .left: target = button.left
        case .right: target = button.right
        }
        guard buttons.indices.contains(target - 1) else { return }
        registers.highlightedButton = target
        if buttons[target - 1].activatesOnSelect { activateButton() }
    }

    public var highlightedButton: DVDButton? {
        guard let buttons = highlights?.buttons else { return nil }
        let index = registers.highlightedButton - 1
        return buttons.indices.contains(index) ? buttons[index] : nil
    }

    /// Run the command of the highlighted button.
    public func activateButton() {
        guard let button = highlightedButton else { return }
        let place = isInMenu ? currentMenuPlace : nil
        let wasInFilm = domain == .title
        if perform(DVDCommandExecutor.execute(button.command, registers: &registers)) {
            if wasInFilm, isInMenu { resumePoint?.isByViewer = true }
            userJumpCount += 1
            pressedMenu = place
        }
    }

    /// Open the root menu of the title set, or the disc menu if there is none.
    /// Returns false if the disc has no menu, or if its root menu is already open.
    @discardableResult
    public func callMenu() -> Bool {
        if domain == .vtsm, let menus = currentVTS?.menus, menus.index(ofMenu: 3) == currentPGCIndex { return false }
        let point = makeResumePoint(cell: 0, isByViewer: true)
        guard openMenu(.vtsMenu(vts: nil, title: nil, id: 3)) || openMenu(.vmgmMenu(id: 2)) else {
            // Some discs do not say where their menu is, but it may have been on screen before.
            guard domain == .title, let topMenu else { return false }
            show(topMenu)
            return true
        }
        resumePoint = point
        userJumpCount += 1
        menusAbove = []
        pressedMenu = nil
        menuWasCalled = true
        awaitsCalledMenu = true
        return true
    }

    // MARK: - Openings

    /// Skip a part of a menu without buttons. Without a sector, this does what the disc does
    /// when the cell ends.
    public func skipOpening(to sector: UInt32? = nil) {
        guard isInOpening else { return }
        userJumpCount += 1
        if let sector {
            phase = .cell
            previousVOBU = nil
            beginVOBU(sector)
            return
        }
        if phase != .pgcStill { completeCell() }
        // The picture to hold was skipped.
        if phase == .pgcStill { enterPostCommands() }
    }

    // MARK: - Seeking

    /// Continue at a VOBU of the current program chain.
    public func seek(cell index: Int, sector: UInt32) {
        guard domain == .title, currentPGC.cellPlaybackTable.indices.contains(index) else { return }
        currentCellIndex = index
        phase = .cell
        previousVOBU = nil
        pictureVOBU = nil
        beginVOBU(sector)
        updateChapter()
        userJumpCount += 1
    }

    /// Read the picture on screen again, and go on from there. In a film, the bookmark is the
    /// place on screen, because reading runs ahead of it.
    public func replay(at bookmark: DVDBookmark? = nil) {
        if let bookmark, domain == .title, bookmark.vtsIndex == currentVTSIndex, bookmark.pgcIndex == currentPGCIndex,
           currentPGC.cellPlaybackTable.indices.contains(bookmark.cellIndex) {
            return seek(cell: bookmark.cellIndex, sector: bookmark.sector)
        }
        guard vobu != nil, phase == .cell || phase == .cellStill || phase == .pgcStill else { return }
        let sector = pictureVOBU ?? currentPGC.cellPlaybackTable[currentCellIndex].firstVOBUStartSector
        phase = .cell
        previousVOBU = nil
        keepsHighlight = highlights != nil
        beginVOBU(sector)
        userJumpCount += 1
    }

    /// Continue at a place saved earlier. Returns false if this disc does not have it.
    public func open(_ bookmark: DVDBookmark) -> Bool {
        guard discInfo.vtsList.indices.contains(bookmark.vtsIndex),
              bookmark.gprm.count == registers.gprm.count, bookmark.sprm.count == registers.sprm.count else { return false }
        let pgcs = discInfo.vtsList[bookmark.vtsIndex].pgcInfoTable
        guard pgcs.indices.contains(bookmark.pgcIndex),
              pgcs[bookmark.pgcIndex].cellPlaybackTable.indices.contains(bookmark.cellIndex) else { return false }
        let cell = pgcs[bookmark.pgcIndex].cellPlaybackTable[bookmark.cellIndex]
        guard cell.firstVOBUStartSector <= cell.lastVOBUStartSector,
              (cell.firstVOBUStartSector...cell.lastVOBUStartSector).contains(bookmark.sector) else { return false }
        registers.gprm = bookmark.gprm
        registers.sprm = bookmark.sprm
        let point = ResumePoint(vtsIndex: bookmark.vtsIndex, pgcIndex: bookmark.pgcIndex, cellIndex: bookmark.cellIndex,
                                sector: bookmark.sector, postCommand: nil, registers: Array(bookmark.sprm[4...8]))
        guard resume(at: point) else { return false }
        updateChapter()
        userJumpCount += 1
        return true
    }

    // MARK: - Going back

    /// Go up one level: from a film to the menu where it was started, and from a menu to the
    /// one before it. Returns false at the top.
    public func goBack() -> Bool {
        if let place = pressedMenu ?? menusAbove.popLast() {
            show(place)
            return true
        }
        if awaitsCalledMenu { return false }
        guard isInMenu, highlights != nil || menuWasCalled else { return callMenu() }
        // The disc cannot say what is above a menu that was called.
        guard menuWasCalled, let topMenu, let menu, !topMenu.isSameMenu(as: menu) else { return false }
        show(topMenu)
        return true
    }

    private var currentMenuPlace: MenuPlace? {
        guard let highlights else { return nil }
        var place = MenuPlace(domain: domain, vtsIndex: currentVTSIndex, pgcIndex: currentPGCIndex,
                              cellIndex: currentCellIndex, buttons: highlights.buttons, registers: registers, firstRegisters: registers)
        if let menu, menu.isSameMenu(as: place) { place.firstRegisters = menu.firstRegisters }
        return place
    }

    /// Keep track of the menus above the current one.
    private func menuAppeared(_ highlights: ButtonHighlights) {
        guard !highlights.buttons.isEmpty, let place = currentMenuPlace else { return }
        let pressed = pressedMenu
        pressedMenu = nil
        awaitsCalledMenu = false
        if let topMenu, topMenu.isSameMenu(as: place) {
            menusAbove = []
            menuWasCalled = false
        } else if let index = menusAbove.firstIndex(where: { $0.isSameMenu(as: place) }) {
            menusAbove.removeSubrange(index...) // A button on the disc went up.
        } else if let pressed {
            // The same layout is another page of the same menu. At the top it is a level, so
            // that Back does not leave the disc.
            if !pressed.looksLike(place) || menusAbove.isEmpty && !pressed.isSamePlace(as: place) { menusAbove.append(pressed) }
        } else if topMenu == nil, !menuWasCalled {
            topMenu = place
        } else if let topMenu, !menuWasCalled, menusAbove.isEmpty {
            menusAbove = [topMenu]
        }
        menu = place
    }

    /// Show a menu again as the user left it.
    private func show(_ place: MenuPlace) {
        let list = place.domain == .vmgm ? discInfo.vmg.menus.pgcs : discInfo.vtsList[place.vtsIndex ?? 0].menus.pgcs
        let point = makeResumePoint(cell: 0, isByViewer: true)
        var restored = place.registers
        // Keep the sound, subtitles and angle, and what the user changed in the menu they leave.
        for index in 1...3 { restored.setSPRM(index, value: registers.getSPRM(index)) }
        if isInMenu, let menu {
            for index in 0..<16 where registers.getGPRM(index) != menu.firstRegisters.getGPRM(index) {
                restored.setGPRM(index, value: registers.getGPRM(index))
            }
        }
        enter(place.domain, vts: place.vtsIndex, pgc: list[place.pgcIndex], index: place.pgcIndex)
        registers = restored
        // From the start of the cell, because later VOBUs may have no picture or button image.
        playCell(place.cellIndex)
        resumePoint = point
        menu = place
        pressedMenu = nil
        keepsHighlight = true
        userJumpCount += 1
    }

    /// Play a title without going through the menus. Returns false if it does not exist.
    @discardableResult
    public func playTitle(_ number: Int, chapter: Int = 1) -> Bool {
        guard jump(toTitle: number, chapter: chapter) else { return false }
        ignoresPreCommandJumps = true
        userJumpCount += 1
        return true
    }

    public var chapter: Int { Int(registers.getSPRM(7)) }

    /// Number of chapters in the current title. 0 in menus.
    public var chapterCount: Int {
        guard domain == .title, let titles = currentVTS?.partOfTitleSearchTable else { return 0 }
        let title = Int(registers.getSPRM(5)) - 1
        return titles.indices.contains(title) ? titles[title].count : 0
    }

    /// Go to a chapter of the current title. Returns false if it does not exist.
    @discardableResult
    public func playChapter(_ number: Int) -> Bool {
        guard domain == .title, jump(toVTSTitle: Int(registers.getSPRM(5)), chapter: number) else { return false }
        ignoresPreCommandJumps = true
        userJumpCount += 1
        return true
    }

    /// Return from a menu to the title it was called from.
    @discardableResult
    public func resume() -> Bool {
        guard isInMenu, let point = resumePoint, resume(at: point) else { return false }
        userJumpCount += 1
        awaitsCalledMenu = false
        return true
    }

    // MARK: - Actions

    /// Carry out a link or jump. Returns false if playback continues where it was.
    @discardableResult
    private func perform(_ action: VMAction) -> Bool {
        switch action {
        case .none, .goto, .break:
            return false

        case .exit:
            phase = .stopped
            return true

        case .link(let target, let button):
            if button > 0 { registers.highlightedButton = button }
            return follow(target)

        case .jumpTitle(let number):
            return stopUnless(jump(toTitle: number, chapter: 1))

        case .jumpVTSTitle(let number):
            return stopUnless(jump(toVTSTitle: number, chapter: 1))

        case .jumpVTSChapter(let title, let chapter):
            return stopUnless(jump(toVTSTitle: title, chapter: chapter))

        case .jumpSystem(let target):
            return stopUnless(openMenu(target))

        case .callSystem(let target, let cell):
            let point = makeResumePoint(cell: cell)
            guard openMenu(target) else { return stopUnless(false) }
            resumePoint = point
            return true
        }
    }

    private func stopUnless(_ success: Bool) -> Bool {
        if !success {
            log.error("Jump target does not exist. Stopping.")
            phase = .stopped
        }
        return true
    }

    private func follow(_ target: LinkTarget) -> Bool {
        let programs = currentPGC.programMap
        let program = currentProgramIndex
        switch target {
        case .stay:
            return false
        case .topCell:
            playCell(currentCellIndex)
        case .nextCell:
            if let next = cellAfterBlock() { playCell(next) } else { enterPostCommands() }
        case .previousCell:
            playCell(max(0, currentCellIndex - 1))
        case .topProgram:
            playProgram(program)
        case .nextProgram:
            if program + 1 < programs.count { playProgram(program + 1) } else { enterPostCommands() }
        case .previousProgram:
            playProgram(max(0, program - 1))
        case .topPGC:
            enter(domain, vts: currentVTSIndex, pgc: currentPGC, index: currentPGCIndex)
        case .nextPGC:
            return stopUnless(startPGC(number: Int(currentPGC.nextPGCNumber)))
        case .previousPGC:
            return startPGC(number: Int(currentPGC.previousPGCNumber))
        case .goUpPGC:
            return startPGC(number: Int(currentPGC.goUpPGCNumber))
        case .tailPGC:
            enterPostCommands()
        case .resume:
            guard let point = resumePoint else { return false }
            return resume(at: point)
        case .pgc(let number):
            return stopUnless(startPGC(number: number))
        case .chapter(let number):
            guard jump(toVTSTitle: Int(registers.getSPRM(5)), chapter: number) else { return false }
            commandIndex = currentPGC.preCommands.count // This link does not run them.
        case .program(let number):
            guard programs.indices.contains(number - 1) else { return false }
            playProgram(number - 1)
        case .cell(let number):
            guard currentPGC.cellPlaybackTable.indices.contains(number - 1) else { return false }
            playCell(number - 1)
        }
        return true
    }

    // MARK: - Programs and chapters

    private var currentProgramIndex: Int {
        currentPGC.programMap.lastIndex { Int($0) <= currentCellIndex + 1 } ?? 0
    }

    private func playProgram(_ index: Int) {
        guard currentPGC.programMap.indices.contains(index) else {
            playCell(0)
            return
        }
        playCell(Int(currentPGC.programMap[index]) - 1)
    }

    /// Keep the chapter register (SPRM 7) in step with the current cell.
    private func updateChapter() {
        guard domain == .title, let vts = currentVTS else { return }
        let title = Int(registers.getSPRM(5)) - 1
        guard vts.partOfTitleSearchTable.indices.contains(title) else { return }
        let program = currentProgramIndex + 1
        let chapter = vts.partOfTitleSearchTable[title].lastIndex {
            Int($0.pgcNumber) == currentPGCIndex + 1 && Int($0.programNumber) <= program
        }
        if let chapter { registers.setSPRM(7, value: UInt16(chapter + 1)) }
    }

    // MARK: - Program chains

    private var currentVTS: VTSInfo? {
        guard let index = currentVTSIndex, discInfo.vtsList.indices.contains(index) else { return nil }
        return discInfo.vtsList[index]
    }

    private func enter(_ domain: Domain, vts: Int?, pgc: ProgramChain, index: Int, cell: Int = 0) {
        self.domain = domain
        currentVTSIndex = vts
        currentPGC = pgc
        currentPGCIndex = index
        currentCellIndex = cell
        startCellIndex = cell
        ignoresPreCommandJumps = false
        commandIndex = 0
        phase = .preCommands
        vobu = nil
        if domain == .title { registers.setSPRM(6, value: UInt16(index + 1)) }
    }

    /// Start another PGC in the current domain. Numbers start at 1.
    private func startPGC(number: Int) -> Bool {
        let list: [ProgramChain]
        switch domain {
        case .firstPlay: return false
        case .vmgm: list = discInfo.vmg.menus.pgcs
        case .vtsm: list = currentVTS?.menus.pgcs ?? []
        case .title: list = currentVTS?.pgcInfoTable ?? []
        }
        guard list.indices.contains(number - 1) else { return false }
        enter(domain, vts: currentVTSIndex, pgc: list[number - 1], index: number - 1)
        return true
    }

    private func jump(toTitle number: Int, chapter: Int) -> Bool {
        guard discInfo.vmg.titleSearchPointers.indices.contains(number - 1) else { return false }
        let title = discInfo.vmg.titleSearchPointers[number - 1]
        return play(vts: Int(title.vtsNumber) - 1, vtsTitle: Int(title.vtsTitleNumber), chapter: chapter)
    }

    private func jump(toVTSTitle number: Int, chapter: Int) -> Bool {
        guard let vts = currentVTSIndex else { return false }
        return play(vts: vts, vtsTitle: number, chapter: chapter)
    }

    private func play(vts vtsIndex: Int, vtsTitle: Int, chapter: Int) -> Bool {
        guard discInfo.vtsList.indices.contains(vtsIndex) else { return false }
        let vts = discInfo.vtsList[vtsIndex]
        guard vts.partOfTitleSearchTable.indices.contains(vtsTitle - 1),
              vts.partOfTitleSearchTable[vtsTitle - 1].indices.contains(chapter - 1) else { return false }
        let part = vts.partOfTitleSearchTable[vtsTitle - 1][chapter - 1]
        let pgcIndex = Int(part.pgcNumber) - 1
        guard vts.pgcInfoTable.indices.contains(pgcIndex) else { return false }
        let pgc = vts.pgcInfoTable[pgcIndex]
        let programIndex = Int(part.programNumber) - 1
        let cell = pgc.programMap.indices.contains(programIndex) ? Int(pgc.programMap[programIndex]) - 1 : 0

        setTitleNumber(vtsTitle, vts: vtsIndex)
        registers.setSPRM(7, value: UInt16(chapter))
        enter(.title, vts: vtsIndex, pgc: pgc, index: pgcIndex, cell: cell)
        return true
    }

    /// Set the title number in the title set, and the matching one on the disc.
    private func setTitleNumber(_ vtsTitle: Int, vts vtsIndex: Int) {
        if let title = discInfo.vmg.titleSearchPointers.firstIndex(where: {
            Int($0.vtsNumber) == vtsIndex + 1 && Int($0.vtsTitleNumber) == vtsTitle
        }) {
            registers.setSPRM(4, value: UInt16(title + 1))
        }
        registers.setSPRM(5, value: UInt16(vtsTitle))
    }

    // MARK: - Menus and resume

    private func openMenu(_ target: SystemTarget) -> Bool {
        let menus = discInfo.vmg.menus
        switch target {
        case .firstPlay:
            enter(.firstPlay, vts: nil, pgc: discInfo.vmg.firstPlayPGC, index: 0)
            return true

        case .vmgmMenu(let id):
            guard let index = menus.index(ofMenu: id) else { return false }
            enter(.vmgm, vts: nil, pgc: menus.pgcs[index], index: index)
            return true

        case .vmgmPGC(let number):
            guard menus.pgcs.indices.contains(number - 1) else { return false }
            enter(.vmgm, vts: nil, pgc: menus.pgcs[number - 1], index: number - 1)
            return true

        case .vtsMenu(let vtsNumber, let title, let id):
            // Title set 0 means the current one.
            let vtsIndex = vtsNumber.flatMap { $0 > 0 ? $0 - 1 : nil } ?? currentVTSIndex
            guard let vtsIndex, discInfo.vtsList.indices.contains(vtsIndex) else { return false }
            let menus = discInfo.vtsList[vtsIndex].menus
            guard let index = menus.index(ofMenu: id) else { return false }
            if let title, title > 0 { setTitleNumber(title, vts: vtsIndex) }
            enter(.vtsm, vts: vtsIndex, pgc: menus.pgcs[index], index: index)
            return true
        }
    }

    /// The point to return to after a menu. Calls from a menu keep the existing point.
    private func makeResumePoint(cell: Int, isByViewer: Bool = false) -> ResumePoint? {
        guard domain == .title, let vts = currentVTSIndex else { return resumePoint }
        return ResumePoint(
            vtsIndex: vts,
            pgcIndex: currentPGCIndex,
            cellIndex: cell > 0 ? cell - 1 : currentCellIndex,
            sector: cell > 0 ? nil : previousVOBU ?? vobu?.start,
            postCommand: cell == 0 && phase == .postCommands ? commandIndex : nil,
            registers: Array(registers.sprm[4...8]),
            isByViewer: isByViewer)
    }

    private func resume(at point: ResumePoint) -> Bool {
        let pgcs = discInfo.vtsList[point.vtsIndex].pgcInfoTable
        guard pgcs.indices.contains(point.pgcIndex),
              pgcs[point.pgcIndex].cellPlaybackTable.indices.contains(point.cellIndex) else { return false }
        enter(.title, vts: point.vtsIndex, pgc: pgcs[point.pgcIndex], index: point.pgcIndex, cell: point.cellIndex)
        for (offset, value) in point.registers.enumerated() { registers.setSPRM(4 + offset, value: value) }
        resumePoint = nil

        if let command = point.postCommand {
            enterPostCommands(at: command)
        } else if let sector = point.sector {
            phase = .cell
            previousVOBU = nil
            beginVOBU(sector)
        } else {
            playCell(point.cellIndex)
        }
        return true
    }

    // MARK: - Streams

    /// Physical number of the subpicture stream to show, or nil if there is none.
    /// - Parameter isWide: Whether the video is 16:9, which can have its own stream.
    public func subpictureStreamNumber(isWide: Bool) -> Int? {
        let control = currentPGC.subpictureStreamControl
        let logical = domain == .title ? Int(registers.getSPRM(2) & 0x3F) : 0
        // Buttons are drawn with stream 0, also when no subtitle is chosen.
        for index in [logical, 0] where control.indices.contains(index) && control[index] & 0x8000_0000 != 0 {
            return Int(control[index] >> (isWide ? 16 : 24)) & 0x1F
        }
        return domain == .title ? nil : 0
    }

    /// Logical numbers of the audio tracks in the current title.
    public var audioTracks: [Int] { currentPGC.audioStreamControl.indices.filter { currentPGC.audioStreamControl[$0] & 0x8000 != 0 } }

    /// Logical number of the audio track that plays.
    public var selectedAudioTrack: Int? {
        let selected = Int(registers.getSPRM(1))
        return audioTracks.contains(selected) ? selected : audioTracks.first
    }

    public func selectAudioTrack(_ number: Int) {
        if audioTracks.contains(number) { registers.setSPRM(1, value: UInt16(number)) }
    }

    /// Logical numbers of the subtitle tracks in the current title.
    public var subtitleTracks: [Int] {
        currentPGC.subpictureStreamControl.indices.filter { currentPGC.subpictureStreamControl[$0] & 0x8000_0000 != 0 }
    }

    /// Logical number of the subtitles that are shown, or nil if they are off.
    public var selectedSubtitleTrack: Int? {
        let register = registers.getSPRM(2)
        return register & 0x40 != 0 && subtitleTracks.contains(Int(register & 0x3F)) ? Int(register & 0x3F) : nil
    }

    /// Show subtitles, or turn them off with nil. Forced ones still appear.
    public func selectSubtitleTrack(_ number: Int?) {
        if let number {
            if subtitleTracks.contains(number) { registers.setSPRM(2, value: 0x40 | UInt16(number)) }
        } else {
            registers.setSPRM(2, value: registers.getSPRM(2) & ~0x40)
        }
    }

    /// Physical number of a logical audio track.
    public func audioStreamNumber(ofTrack number: Int) -> Int { Int(currentPGC.audioStreamControl[number] >> 8) & 0x07 }

    /// Whether to show all subpictures, or only forced ones.
    public var showsSubtitles: Bool { domain != .title || registers.getSPRM(2) & 0x40 != 0 }

    /// Physical number of the audio stream to play, or nil if there is none.
    public var audioStreamNumber: Int? {
        let control = currentPGC.audioStreamControl
        func physical(_ logical: Int) -> Int? {
            guard control.indices.contains(logical), control[logical] & 0x8000 != 0 else { return nil }
            return Int(control[logical] >> 8) & 0x07
        }
        guard domain == .title else { return physical(0) ?? 0 }
        return physical(Int(registers.getSPRM(1))) ?? control.indices.lazy.compactMap(physical).first
    }
}
