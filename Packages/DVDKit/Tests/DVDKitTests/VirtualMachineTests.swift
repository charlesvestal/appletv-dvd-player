import Foundation
import Testing
@testable import DVDKit

/// Command flow that the test discs do not cover. TraceTests in DVDPlaybackCore covers playback.
@Suite("Virtual machine")
struct VirtualMachineTests {
    private typealias Bytes = (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)

    private func chain(pre: [Bytes] = [], cells: UInt32 = 0) -> ProgramChain {
        let time = DVDTime(hours: 0, minutes: 0, seconds: 1, frames: 0, frameRate: .fps25)
        let table = (0..<cells).map {
            CellPlayback(
                blockMode: .notInBlock, blockType: .none, seamlessPlayback: false, interleaved: false,
                stcDiscontinuity: false, seamlessAngle: false, playbackTime: time,
                firstVOBUStartSector: $0 * 100, firstILVUEndSector: 0,
                lastVOBUStartSector: $0 * 100, lastVOBUEndSector: $0 * 100 + 99)
        }
        return ProgramChain(
            preCommands: pre.map { DVDCommand(bytes: $0) }, postCommands: [], cellCommands: [],
            programMap: (0..<cells).map { UInt8($0 + 1) }, cellPlaybackTable: table, playbackTime: time,
            audioStreamControl: [], subpictureStreamControl: [],
            nextPGCNumber: 0, previousPGCNumber: 0, goUpPGCNumber: 0,
            stillTime: 0, pgPlaybackMode: 0, palette: [])
    }

    private func machine(_ commands: [Bytes], title: ProgramChain? = nil, menus: MenuTable = MenuTable()) -> DVDVirtualMachine {
        var video = IFOReader(data: Data([0x40, 0]))
        let attributes = try! VideoAttributes(from: &video)
        // Title 1: title set 1, title 1, one angle, two chapters
        var pointer = IFOReader(data: Data([0, 1, 0, 2, 0, 0, 1, 1, 0, 0, 0, 0]))
        let vmg = VMGInfo(
            titleSearchPointers: title == nil ? [] : [try! TitleSearchPointer(from: &pointer)],
            firstPlayPGC: chain(pre: commands), menus: MenuTable(),
            menuVideoAttributes: attributes, menuAudioAttributes: [], menuSubpictureAttributes: [], numberOfVTS: 1)
        let vts = title.map {
            VTSInfo(vtsNumber: 1, pgcInfoTable: [$0],
                    partOfTitleSearchTable: [[PartOfTitle(pgcNumber: 1, programNumber: 1),
                                              PartOfTitle(pgcNumber: 1, programNumber: 2)]],
                    cellAddressTable: [], menus: menus, videoAttributes: attributes,
                    audioAttributes: [], menuAudioAttributes: [], menuVideoAttributes: attributes,
                    subpictureAttributes: [])
        }
        let vm = DVDVirtualMachine(discInfo: DVDDiscInfo(vmg: vmg, vtsList: vts.map { [$0] } ?? []))
        vm.start()
        return vm
    }

    private func set(_ register: UInt8, _ value: UInt8) -> Bytes { (0x71, 0, 0, register, 0, value, 0, 0) }

    @Test func gotoSkipsCommands() {
        let vm = machine([(0, 1, 0, 0, 0, 0, 0, 3), set(0, 1), set(1, 2)])
        #expect(vm.nextAction() == .stop)
        #expect(vm.registers.getGPRM(0) == 0)
        #expect(vm.registers.getGPRM(1) == 2)
    }

    @Test func breakEndsTheList() {
        let vm = machine([set(0, 1), (0, 2, 0, 0, 0, 0, 0, 0), set(0, 9)])
        #expect(vm.nextAction() == .stop)
        #expect(vm.registers.getGPRM(0) == 1)
    }

    @Test func endlessLoopStops() {
        #expect(machine([(0, 1, 0, 0, 0, 0, 0, 1)]).nextAction() == .stop)
    }

    @Test func jumpToMissingTitleStops() {
        #expect(machine([(0x30, 2, 0, 0, 0, 9, 0, 0)]).nextAction() == .stop)
    }

    private let playTitle1: Bytes = (0x30, 2, 0, 0, 0, 1, 0, 0)
    private let exit: Bytes = (0x30, 1, 0, 0, 0, 0, 0, 0)

    @Test func chapterLinkSkipsPreCommands() {
        // The title adds 1 to register 0, then links to chapter 2.
        let title = chain(pre: [(0x73, 0, 0, 0, 0, 1, 0, 0), (0x20, 5, 0, 0, 0, 0, 0, 2)], cells: 2)
        let vm = machine([playTitle1], title: title)
        #expect(vm.nextAction() == .cellChange)
        #expect(vm.currentCellIndex == 1)
        #expect(vm.registers.getGPRM(0) == 1)
    }

    @Test func titleChosenByUserPlaysDespiteJump() {
        let title = chain(pre: [exit], cells: 2)
        #expect(machine([playTitle1], title: title).nextAction() == .stop)

        let vm = machine([], title: title)
        #expect(vm.playTitle(1))
        #expect(vm.nextAction() == .cellChange)
        #expect(!vm.playTitle(2))
    }

    /// Escape from L.A. compares the title number in its menu to keep the chosen sound and subtitles.
    @Test func menuOfATitleSetsBothTitleNumbers() {
        // Jump to the root menu of title 1 in title set 1.
        let vm = machine([(0x30, 6, 0, 1, 1, 0x83, 0, 0)], title: chain(cells: 1),
                         menus: MenuTable(pgcs: [chain(cells: 1)], entryCodes: [0x83]))
        vm.registers.setSPRM(4, value: 9)
        #expect(vm.nextAction() == .cellChange)
        #expect(vm.domain == .vtsm)
        #expect(vm.registers.getSPRM(4) == 1)
        #expect(vm.registers.getSPRM(5) == 1)
    }
}
