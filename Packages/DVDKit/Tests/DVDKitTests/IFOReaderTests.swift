import Testing
@testable import DVDKit
import Foundation

@Suite("IFOReader Tests")
struct IFOReaderTests {

    @Test("Read big-endian UInt8/16/32")
    func readIntegers() throws {
        let data = Data([0xAB, 0xCD, 0xEF, 0x01, 0x02, 0x03, 0x04])
        var reader = IFOReader(data: data)

        #expect(try reader.readUInt8() == 0xAB)
        #expect(try reader.readUInt16() == 0xCDEF)
        #expect(try reader.readUInt32() == 0x01020304)
        #expect(reader.remaining == 0)
        #expect(reader.isAtEnd == true)
    }

    @Test("Read bytes returns correct slice")
    func readBytes() throws {
        let data = Data([0x01, 0x02, 0x03, 0x04, 0x05])
        var reader = IFOReader(data: data)
        let slice = try reader.readBytes(3)
        #expect(Array(slice) == [0x01, 0x02, 0x03])
        #expect(reader.position == 3)
    }

    @Test("Skip advances position")
    func skip() throws {
        let data = Data([0x01, 0x02, 0x03, 0x04])
        var reader = IFOReader(data: data)
        try reader.skip(2)
        #expect(try reader.readUInt8() == 0x03)
    }

    @Test("Seek to absolute offset")
    func seek() throws {
        let data = Data([0xAA, 0xBB, 0xCC, 0xDD])
        var reader = IFOReader(data: data)
        try reader.seek(to: 3)
        #expect(try reader.readUInt8() == 0xDD)
    }

    @Test("Seek to end is valid (for boundary)")
    func seekToEnd() throws {
        let data = Data([0x01, 0x02])
        var reader = IFOReader(data: data)
        try reader.seek(to: 2)
        #expect(reader.isAtEnd == true)
        #expect(reader.remaining == 0)
    }

    @Test("Read past end throws outOfBounds")
    func readPastEnd() throws {
        let data = Data([0x01])
        var reader = IFOReader(data: data)
        _ = try reader.readUInt8()
        #expect(throws: IFOReaderError.self) {
            try reader.readUInt8()
        }
    }

    @Test("Seek out of range throws")
    func seekOutOfRange() throws {
        let data = Data([0x01, 0x02])
        var reader = IFOReader(data: data)
        #expect(throws: IFOReaderError.self) {
            try reader.seek(to: 5)
        }
    }

    @Test("Seek negative throws")
    func seekNegative() throws {
        let data = Data([0x01])
        var reader = IFOReader(data: data)
        #expect(throws: IFOReaderError.self) {
            try reader.seek(to: -1)
        }
    }

    @Test("Sector seek calculates correctly")
    func seekToSector() throws {
        let data = Data(repeating: 0, count: 2048 * 3)
        var reader = IFOReader(data: data)
        try reader.seekToSector(2)
        #expect(reader.position == 4096)
    }

    @Test("Empty data reports zero remaining")
    func emptyData() {
        let reader = IFOReader(data: Data())
        #expect(reader.remaining == 0)
        #expect(reader.isAtEnd == true)
    }

    @Test("readUInt16 with insufficient data throws")
    func readUInt16InsufficientData() throws {
        let data = Data([0x01])
        var reader = IFOReader(data: data)
        #expect(throws: IFOReaderError.self) {
            try reader.readUInt16()
        }
    }

    @Test("readUInt32 with insufficient data throws")
    func readUInt32InsufficientData() throws {
        let data = Data([0x01, 0x02, 0x03])
        var reader = IFOReader(data: data)
        #expect(throws: IFOReaderError.self) {
            try reader.readUInt32()
        }
    }
}
