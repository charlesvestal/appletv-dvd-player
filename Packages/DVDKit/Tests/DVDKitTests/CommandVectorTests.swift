import Foundation
import Testing
@testable import DVDKit

/// Compares command execution with results from libdvdnav.
/// Fixtures/commands.txt is the output of tools/dvdnav-reference/commands.c.
@Suite("Commands match libdvdnav")
struct CommandVectorTests {
    @Test func allVectors() throws {
        let url = try #require(Bundle.module.url(forResource: "commands", withExtension: "txt", subdirectory: "Fixtures"))
        var registers = DVDRegisters()
        var count = 0
        for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n") {
            if line == "R" {
                registers = DVDRegisters()
                for i in 0..<16 { registers.setGPRM(i, value: UInt16(i * 0x0111)) }
                continue
            }
            let fields = line.split(separator: " ").map(String.init)
            let b = stride(from: 0, to: 16, by: 2).map { hex(fields[0].dropFirst($0).prefix(2)) }.map(UInt8.init)
            let command = DVDCommand(bytes: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7]))

            let action = DVDCommandExecutor.execute(command, registers: &registers)
            #expect(describe(action) == fields[1...4].map { hex($0) }, "link of \(line)")
            #expect((0..<16).map { Int(registers.getGPRM($0)) }
                    == (0..<16).map { hex(fields[5].dropFirst($0 * 4).prefix(4)) }, "GPRM after \(line)")
            #expect([1, 2, 3, 8].map { Int(registers.getSPRM($0)) } == fields[6...9].map { hex($0) }, "SPRM after \(line)")

            // Continue from the reference state so one failure does not cause others.
            for i in 0..<16 { registers.setGPRM(i, value: UInt16(hex(fields[5].dropFirst(i * 4).prefix(4)))) }
            for (i, n) in [1, 2, 3, 8].enumerated() { registers.setSPRM(n, value: UInt16(hex(fields[6 + i]))) }
            count += 1
        }
        #expect(count == 3000)
    }

    private func hex(_ text: some StringProtocol) -> Int { Int(text, radix: 16)! }

    /// libdvdnav's number for the action, followed by its operands.
    private func describe(_ action: VMAction) -> [Int] {
        func pad(_ values: Int...) -> [Int] { values + Array(repeating: 0, count: 4 - values.count) }
        switch action {
        case .none, .goto, .break: return pad(0)
        case .exit: return pad(21)
        case .jumpTitle(let title): return pad(22, title)
        case .jumpVTSTitle(let title): return pad(23, title)
        case .jumpVTSChapter(let title, let chapter): return pad(24, title, chapter)
        case .jumpSystem(.firstPlay): return pad(25)
        case .jumpSystem(.vmgmMenu(let id)): return pad(26, id)
        case .jumpSystem(.vtsMenu(let vts, let title, let id)): return pad(27, vts ?? -1, title ?? -1, id)
        case .jumpSystem(.vmgmPGC(let number)): return pad(28, number)
        case .callSystem(.firstPlay, let cell): return pad(29, cell)
        case .callSystem(.vmgmMenu(let id), let cell): return pad(30, id, cell)
        case .callSystem(.vtsMenu(_, _, let id), let cell): return pad(31, id, cell)
        case .callSystem(.vmgmPGC(let number), let cell): return pad(32, number, cell)
        case .link(let target, let button):
            switch target {
            case .stay: return pad(0, button)
            case .topCell: return pad(1, button)
            case .nextCell: return pad(2, button)
            case .previousCell: return pad(3, button)
            case .topProgram: return pad(5, button)
            case .nextProgram: return pad(6, button)
            case .previousProgram: return pad(7, button)
            case .topPGC: return pad(9, button)
            case .nextPGC: return pad(10, button)
            case .previousPGC: return pad(11, button)
            case .goUpPGC: return pad(12, button)
            case .tailPGC: return pad(13, button)
            case .resume: return pad(16, button)
            case .pgc(let number): return pad(17, number)
            case .chapter(let number): return pad(18, number, button)
            case .program(let number): return pad(19, number, button)
            case .cell(let number): return pad(20, number, button)
            }
        }
    }
}
