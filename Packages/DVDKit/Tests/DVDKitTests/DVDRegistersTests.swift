import Testing
@testable import DVDKit

@Suite("DVDRegisters Tests")
struct DVDRegistersTests {

    @Test("Default SPRM values")
    func defaults() {
        let regs = DVDRegisters()
        #expect(regs.getSPRM(0) == 0x656E) // "en"
        #expect(regs.getSPRM(3) == 1)       // angle
        #expect(regs.highlightedButton == 1)
        #expect(regs.getSPRM(13) == 15)     // parental level
        #expect(regs.getSPRM(20) == 0x01)   // region 1
    }

    @Test("GPRMs initialized to zero")
    func gprmDefaults() {
        let regs = DVDRegisters()
        for i in 0..<16 {
            #expect(regs.getGPRM(i) == 0)
        }
    }

    @Test("GPRM read/write")
    func gprmReadWrite() {
        var regs = DVDRegisters()
        regs.setGPRM(0, value: 42)
        regs.setGPRM(15, value: 0xFFFF)
        #expect(regs.getGPRM(0) == 42)
        #expect(regs.getGPRM(15) == 0xFFFF)
    }

    @Test("SPRM read/write")
    func sprmReadWrite() {
        var regs = DVDRegisters()
        regs.setSPRM(3, value: 2) // set angle to 2
        #expect(regs.getSPRM(3) == 2)
    }

    @Test("Out of bounds returns zero / does nothing")
    func outOfBounds() {
        var regs = DVDRegisters()
        #expect(regs.getGPRM(16) == 0)
        #expect(regs.getGPRM(-1) == 0)
        #expect(regs.getSPRM(24) == 0)
        regs.setGPRM(16, value: 99) // should not crash
        regs.setGPRM(-1, value: 99) // should not crash
    }
}
