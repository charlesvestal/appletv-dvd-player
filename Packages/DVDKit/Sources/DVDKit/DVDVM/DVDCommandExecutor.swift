import Foundation

/// Where a link command goes, within the current domain.
public enum LinkTarget: Sendable, Equatable {
    /// Only change the highlighted button.
    case stay
    case topCell, nextCell, previousCell
    case topProgram, nextProgram, previousProgram
    case topPGC, nextPGC, previousPGC, goUpPGC, tailPGC
    case resume
    case pgc(Int), chapter(Int), program(Int), cell(Int)
}

/// Target of a JumpSS or CallSS command.
public enum SystemTarget: Sendable, Equatable {
    case firstPlay
    case vmgmMenu(id: Int)
    /// `vts` and `title` are nil for CallSS, which stays in the current title set.
    case vtsMenu(vts: Int?, title: Int?, id: Int)
    case vmgmPGC(Int)
}

/// What the virtual machine must do after a command.
public enum VMAction: Sendable, Equatable {
    case none
    case goto(line: Int)
    case `break`
    case exit
    /// `button` is the button to highlight, or 0 to keep the current one.
    case link(LinkTarget, button: Int)
    case jumpTitle(Int)
    case jumpVTSTitle(Int)
    case jumpVTSChapter(title: Int, chapter: Int)
    case jumpSystem(SystemTarget)
    /// `resumeCell` is the cell to resume at, or 0 for the current position.
    case callSystem(SystemTarget, resumeCell: Int)
}

/// Runs a single 8-byte DVD navigation command.
///
/// Byte 0: type (bits 7-5), "set operand is immediate" (bit 4), set operation (bits 3-0).
/// Byte 1: "compare operand is immediate" (bit 7), comparison (bits 6-4), link or jump (bits 3-0).
/// The meaning of bytes 2-7 depends on the type.
public enum DVDCommandExecutor {

    public static func execute(_ command: DVDCommand, registers: inout DVDRegisters) -> VMAction {
        let c = Fields(command)
        switch c.type {
        case 0:
            guard c.compare(c.register(3, registers), c.compareOperand(at: 4, registers)) else { return .none }
            switch c.sub {
            case 1: return .goto(line: Int(c.bytes[7]))
            case 2: return .break
            case 3: return .goto(line: Int(c.bytes[7])) // SetTmpPML: parental level is always allowed
            default: return .none
            }

        case 1 where c.setImmediate:
            guard c.compare(c.register(6, registers), c.register(7, registers)) else { return .none }
            return jump(c)

        case 1:
            guard c.compare(c.register(3, registers), c.compareOperand(at: 4, registers)) else { return .none }
            return link(c)

        case 2:
            guard c.compare(c.register(6, registers), c.register(7, registers)) else { return .none }
            systemSet(c, &registers)
            return link(c)

        case 3:
            guard c.compare(c.register(2, registers), c.compareOperand(at: 6, registers)) else { return .none }
            set(c, destination: 3, operand: 4, &registers)
            return link(c)

        case 4: // Set, then compare the new value and link
            set(c, destination: 1, operand: 2, &registers)
            guard c.compareDestination(registers) else { return .none }
            return linkSubset(c)

        case 5: // Compare, then set and link
            guard c.compareDestination(registers) else { return .none }
            set(c, destination: 1, operand: 2, &registers)
            return linkSubset(c)

        case 6: // Compare, then set. Always link.
            if c.compareDestination(registers) {
                set(c, destination: 1, operand: 2, &registers)
            }
            return linkSubset(c)

        default:
            return .none
        }
    }

    // MARK: - Fields

    private struct Fields {
        let bytes: [UInt8]

        init(_ command: DVDCommand) {
            let b = command.bytes
            bytes = [b.0, b.1, b.2, b.3, b.4, b.5, b.6, b.7]
        }

        var type: UInt8 { bytes[0] >> 5 }
        var setImmediate: Bool { bytes[0] & 0x10 != 0 }
        var setOperation: UInt8 { bytes[0] & 0x0F }
        var compareImmediate: Bool { bytes[1] & 0x80 != 0 }
        var sub: UInt8 { bytes[1] & 0x0F }

        func word(_ index: Int) -> UInt16 { UInt16(bytes[index]) << 8 | UInt16(bytes[index + 1]) }

        /// Value of the register named by a byte. Bit 7 selects system registers.
        func register(_ index: Int, _ registers: DVDRegisters) -> UInt16 {
            let id = bytes[index]
            return id & 0x80 != 0 ? registers.getSPRM(Int(id & 0x1F)) : registers.getGPRM(Int(id & 0x0F))
        }

        func compareOperand(at index: Int, _ registers: DVDRegisters) -> UInt16 {
            compareImmediate ? word(index) : register(index + 1, registers)
        }

        func setOperand(at index: Int, _ registers: DVDRegisters) -> UInt16 {
            setImmediate ? word(index) : register(index + 1, registers)
        }

        /// True if the comparison holds or the command has none.
        func compare(_ a: @autoclosure () -> UInt16, _ b: @autoclosure () -> UInt16) -> Bool {
            switch (bytes[1] >> 4) & 0x07 {
            case 1: return a() & b() != 0
            case 2: return a() == b()
            case 3: return a() != b()
            case 4: return a() >= b()
            case 5: return a() > b()
            case 6: return a() <= b()
            case 7: return a() < b()
            default: return true
            }
        }

        /// Comparison of types 4 to 6, which use the register that is set.
        func compareDestination(_ registers: DVDRegisters) -> Bool {
            compare(registers.getGPRM(Int(sub)), compareOperand(at: 4, registers))
        }
    }

    // MARK: - Set

    private static func set(_ c: Fields, destination: Int, operand: Int, _ registers: inout DVDRegisters) {
        let index = Int(c.bytes[destination] & 0x0F)
        let old = Int(registers.getGPRM(index))
        let value = Int(c.setOperand(at: operand, registers))

        let result: Int
        switch c.setOperation {
        case 1: result = value
        case 2: // Swap
            registers.setGPRM(Int(c.bytes[operand + 1] & 0x0F), value: UInt16(old))
            result = value
        case 3: result = min(old + value, 0xFFFF)
        case 4: result = max(old - value, 0)
        case 5: result = min(old * value, 0xFFFF)
        case 6: result = value == 0 ? 0xFFFF : old / value
        case 7: result = value == 0 ? 0xFFFF : old % value
        case 8: result = value == 0 ? 0 : Int.random(in: 1...value)
        case 9: result = old & value
        case 10: result = old | value
        case 11: result = old ^ value
        default: return
        }
        registers.setGPRM(index, value: UInt16(result))
    }

    private static func systemSet(_ c: Fields, _ registers: inout DVDRegisters) {
        switch c.setOperation {
        case 1: // Audio, subpicture and angle, each with its own "present" bit
            for (byte, sprm) in [(3, 1), (4, 2), (5, 3)] where c.bytes[byte] & 0x80 != 0 {
                let value = c.bytes[byte] & 0x7F
                registers.setSPRM(sprm, value: c.setImmediate
                    ? UInt16(value) : registers.getGPRM(Int(value & 0x0F)))
            }
        case 2: // Navigation timer
            registers.setSPRM(9, value: c.setOperand(at: 2, registers))
            registers.setSPRM(10, value: c.word(4) & 0x7FFF)
        case 3: // Set a GPRM and choose counter or register mode
            registers.setGPRM(Int(c.bytes[5] & 0x0F), value: c.setOperand(at: 2, registers),
                              counting: c.bytes[5] & 0x80 != 0)
        case 6: // Highlighted button
            registers.setSPRM(8, value: c.setOperand(at: 4, registers))
        default:
            break
        }
    }

    // MARK: - Link and jump

    private static func link(_ c: Fields) -> VMAction {
        let button = Int(c.bytes[6] >> 2)
        switch c.sub {
        case 1: return linkSubset(c)
        case 4: return .link(.pgc(Int(c.word(6) & 0x7FFF)), button: 0)
        case 5: return .link(.chapter(Int(c.word(6) & 0x03FF)), button: button)
        case 6: return .link(.program(Int(c.bytes[7] & 0x7F)), button: button)
        case 7: return .link(.cell(Int(c.bytes[7])), button: button)
        default: return .none
        }
    }

    private static func linkSubset(_ c: Fields) -> VMAction {
        let target: LinkTarget
        let button = Int(c.bytes[6] >> 2)
        switch c.bytes[7] & 0x1F {
        case 0x00 where button > 0: target = .stay
        case 0x01: target = .topCell
        case 0x02: target = .nextCell
        case 0x03: target = .previousCell
        case 0x05: target = .topProgram
        case 0x06: target = .nextProgram
        case 0x07: target = .previousProgram
        case 0x09: target = .topPGC
        case 0x0A: target = .nextPGC
        case 0x0B: target = .previousPGC
        case 0x0C: target = .goUpPGC
        case 0x0D: target = .tailPGC
        case 0x10: target = .resume
        default: return .none
        }
        return .link(target, button: button)
    }

    private static func jump(_ c: Fields) -> VMAction {
        let title = Int(c.bytes[5] & 0x7F)
        let menu = Int(c.bytes[5] & 0x0F)
        let menuPGC = Int(c.word(2) & 0x7FFF)
        switch c.sub {
        case 1: return .exit
        case 2: return .jumpTitle(title)
        case 3: return .jumpVTSTitle(title)
        case 5: return .jumpVTSChapter(title: title, chapter: Int(c.word(2) & 0x03FF))
        case 6:
            switch c.bytes[5] >> 6 {
            case 0: return .jumpSystem(.firstPlay)
            case 1: return .jumpSystem(.vmgmMenu(id: menu))
            case 2: return .jumpSystem(.vtsMenu(vts: Int(c.bytes[4]), title: Int(c.bytes[3]), id: menu))
            default: return .jumpSystem(.vmgmPGC(menuPGC))
            }
        case 8:
            let cell = Int(c.bytes[4])
            switch c.bytes[5] >> 6 {
            case 0: return .callSystem(.firstPlay, resumeCell: cell)
            case 1: return .callSystem(.vmgmMenu(id: menu), resumeCell: cell)
            case 2: return .callSystem(.vtsMenu(vts: nil, title: nil, id: menu), resumeCell: cell)
            default: return .callSystem(.vmgmPGC(menuPGC), resumeCell: cell)
            }
        default: return .none
        }
    }
}
