import Foundation
import DVDKit
import os

private let log = Logger(subsystem: "com.dvdplayer", category: "NativeDVDNavigator")

/// Pure-Swift DVD navigator that replaces libdvdnav.
/// Uses DVDKit's virtual machine, VOB reader, and PCI parser.
public final class NativeDVDNavigator: PlaybackNavigatorProtocol, @unchecked Sendable {
    private let provider: DVDFileProvider
    private let discInfo: DVDDiscInfo
    private let vm: DVDVirtualMachine
    private let vobReader: VOBReader
    private var lastBlock: Data
    private var currentPCI: PCIButtonInfo?

    /// Tracks the current file map state to avoid redundant reloads.
    private enum FileMapState: Equatable {
        case none
        case vmgmMenu                  // VIDEO_TS.VOB
        case vtsMenu(vtsNumber: Int)   // VTS_xx_0.VOB
        case vtsTitle(vtsNumber: Int)  // VTS_xx_1.VOB, VTS_xx_2.VOB, ...
    }
    private var fileMapState: FileMapState = .none

    public init(provider: DVDFileProvider) async throws {
        self.provider = provider
        log.info("Loading disc info...")
        self.discInfo = try await DVDDiscLoader.load(provider: provider)
        log.info("Disc loaded: \(self.discInfo.vmg.titleSearchPointers.count) titles, \(self.discInfo.vtsList.count) VTS")
        self.vm = DVDVirtualMachine(discInfo: discInfo)
        self.vobReader = VOBReader(provider: provider)
        self.lastBlock = Data(count: 2048)
        vm.start()
        log.info("VM started, domain=\(String(describing: self.vm.domain)), pgcState=\(String(describing: self.vm.pgcState))")
    }

    // MARK: - PlaybackNavigatorProtocol

    private var eventCount = 0

    public func nextEvent() async throws -> DVDNavigationEvent {
        while true {
            let result = vm.nextAction()
            eventCount += 1

            if eventCount <= 50 {
                log.debug("VM step #\(self.eventCount): \(String(describing: result)), domain=\(String(describing: self.vm.domain)), pgcState=\(String(describing: self.vm.pgcState)), cell=\(self.vm.currentCellIndex), sector=\(self.vm.currentSector)")
            }

            switch result {
            case .readSector(let vtsNum, let sector):
                do {
                    try await ensureFileMap(vtsNumber: vtsNum)
                } catch {
                    log.error("ensureFileMap failed: \(error)")
                    throw error
                }
                do {
                    lastBlock = try await vobReader.readSector(sector)
                } catch {
                    log.error("readSector(\(sector)) failed: \(error)")
                    throw error
                }
                if PCIParser.isNavPack(lastBlock) {
                    currentPCI = PCIParser.parseButtons(from: lastBlock)
                    if let pci = currentPCI {
                        log.debug("NAV pack: \(pci.buttonCount) buttons, forcedSelect=\(pci.forcedSelectButton), forcedActivate=\(pci.forcedActivateButton)")
                        // Forced select: auto-highlight a specific button
                        if pci.forcedSelectButton > 0,
                           pci.forcedSelectButton <= pci.buttonCount {
                            vm.registers.setSPRM(8, value: UInt16(pci.forcedSelectButton))
                        }
                        // Forced activate: auto-press a button immediately
                        if pci.forcedActivateButton > 0,
                           pci.forcedActivateButton <= pci.buttons.count {
                            let cmd = pci.buttons[pci.forcedActivateButton - 1].command
                            vm.handleButtonActivation(command: cmd)
                            continue // Re-enter loop — activation may have changed VM state
                        }
                    }
                    return .navPacket
                }
                return .block

            case .stillFrame(let seconds):
                log.info("Still frame: \(seconds)s")
                return .stillFrame(seconds: Int(seconds))

            case .stop:
                log.info("VM returned .stop after \(self.eventCount) steps, domain=\(String(describing: self.vm.domain))")
                return .stop

            case .vtsChange:
                log.info("VTS change, domain=\(String(describing: self.vm.domain))")
                await vobReader.invalidateBuffer()
                fileMapState = .none  // Force file map reload on next read
                return .vtsChange

            case .cellChange:
                log.info("Cell change: cell=\(self.vm.currentCellIndex)")
                return .cellChange

            case .streamChange:
                return .audioStreamChange

            case .continueExecution:
                continue
            }
        }
    }

    public func send(_ command: DVDRemoteCommand) async throws {
        switch command {
        case .up:
            vm.handleNavigation(.up, pciButtons: currentPCI?.buttons)
        case .down:
            vm.handleNavigation(.down, pciButtons: currentPCI?.buttons)
        case .left:
            vm.handleNavigation(.left, pciButtons: currentPCI?.buttons)
        case .right:
            vm.handleNavigation(.right, pciButtons: currentPCI?.buttons)
        case .select:
            guard let pci = currentPCI, !pci.buttons.isEmpty else { return }
            let btnIdx = max(0, Int(vm.registers.getSPRM(8)) - 1)
            guard btnIdx < pci.buttons.count else { return }
            let cmd = pci.buttons[btnIdx].command
            vm.handleButtonActivation(command: cmd)
        case .menu:
            vm.callMenu()
        }
    }

    public func setAngle(_ angle: Int) async throws {
        let total = try await getAngleInfo().total
        let clamped = max(1, min(angle, total))
        vm.registers.setSPRM(3, value: UInt16(clamped))
    }

    public func getAngleInfo() async throws -> (current: Int, total: Int) {
        let current = Int(vm.registers.getSPRM(3))
        let titleNum = Int(vm.registers.getSPRM(4))
        let total: Int
        if titleNum >= 1, titleNum <= discInfo.vmg.titleSearchPointers.count {
            total = Int(discInfo.vmg.titleSearchPointers[titleNum - 1].numberOfAngles)
        } else {
            total = 1
        }
        return (max(1, current), max(1, total))
    }

    public func lastBlockData() -> Data {
        lastBlock
    }

    public func stillSkip() async throws {
        vm.skipStill()
    }

    public func waitSkip() async throws {
        vm.skipStill()
    }

    public var isInMenu: Bool {
        vm.domain == .vmgm || vm.domain == .vtsm
    }

    // MARK: - File Map Management

    /// Load the correct VOB file map based on current VM domain and VTS number.
    private func ensureFileMap(vtsNumber: Int?) async throws {
        let needed = neededFileMapState(vtsNumber: vtsNumber)
        guard needed != fileMapState else { return }

        let map: VOBFileMap
        switch needed {
        case .vmgmMenu:
            map = try await VOBFileMap.forMenuVOBs(provider: provider)
        case .vtsMenu(let vts):
            map = try await VOBFileMap.forVTSMenuVOBs(vtsNumber: vts, provider: provider)
        case .vtsTitle(let vts):
            map = try await VOBFileMap.forTitleVOBs(vtsNumber: vts, provider: provider)
        case .none:
            return
        }

        await vobReader.setFileMap(map)
        fileMapState = needed
    }

    /// Determine which VOB file set we need based on VM domain.
    private func neededFileMapState(vtsNumber: Int?) -> FileMapState {
        switch vm.domain {
        case .firstPlay, .vmgm:
            // VMG menus use VIDEO_TS.VOB
            return .vmgmMenu
        case .vtsm:
            // VTS menus use VTS_xx_0.VOB
            if let vts = vtsNumber {
                return .vtsMenu(vtsNumber: vts)
            }
            return .vmgmMenu // fallback
        case .title:
            // Title playback uses VTS_xx_1.VOB, VTS_xx_2.VOB, ...
            if let vts = vtsNumber {
                return .vtsTitle(vtsNumber: vts)
            }
            return .none
        }
    }
}
