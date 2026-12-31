import Foundation
import Testing
@testable import DVDKit

/// Command flow that the test discs do not cover. TraceTests in DVDPlaybackCore covers playback.
@Suite("Virtual machine")
struct VirtualMachineTests {
    private typealias Bytes = (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)

    private func machine(_ commands: [Bytes]) -> DVDVirtualMachine {
        let time = try! DVDTime(from: &reader)
        let pgc = ProgramChain(
            preCommands: commands.map { DVDCommand(bytes: $0) }, postCommands: [], cellCommands: [],
            programMap: [], cellPlaybackTable: [], playbackTime: time,
            audioStreamControl: [], subpictureStreamControl: [],
            nextPGCNumber: 0, previousPGCNumber: 0, goUpPGCNumber: 0,
            stillTime: 0, pgPlaybackMode: 0, palette: [])
        var video = IFOReader(data: Data([0x40, 0]))
        let vmg = VMGInfo(
            titleSearchPointers: [], firstPlayPGC: pgc, menus: MenuTable(),
            menuVideoAttributes: try! VideoAttributes(from: &video), menuAudioAttributes: [],
            menuSubpictureAttributes: [], numberOfVTS: 0)
        let vm = DVDVirtualMachine(discInfo: DVDDiscInfo(vmg: vmg, vtsList: []))
        vm.start()
        return vm
    }
    private var reader: IFOReader {
        get { IFOReader(data: Data([0, 0, 0, 0xC0])) }
        nonmutating set {}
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
}
