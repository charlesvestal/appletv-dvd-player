import Testing
@testable import DVDKit
import Foundation

@Suite("IFOTypes Tests")
struct IFOTypesTests {

    @Test("DVDTime parses BCD correctly")
    func dvdTimeBCD() throws {
        // 01:23:45 with 12 frames @ 25fps
        // BCD: 0x01, 0x23, 0x45, frame_rate_bits(01) | 0x12
        // frame rate 01 = 25fps, so high 2 bits = 0b01 = 0x40
        let data = Data([0x01, 0x23, 0x45, UInt8(0x40 | 0x12)])
        var reader = IFOReader(data: data)
        let time = try DVDTime(from: &reader)
        #expect(time.hours == 1)
        #expect(time.minutes == 23)
        #expect(time.seconds == 45)
        #expect(time.frames == 12)
        #expect(time.frameRate == DVDTime.FrameRate.fps25)
    }

    @Test("DVDTime 30fps frame rate")
    func dvdTime30fps() throws {
        // 00:05:30 with 15 frames @ 30fps
        // frame rate 11 = 30fps, so high 2 bits = 0b11 = 0xC0
        let data = Data([0x00, 0x05, 0x30, UInt8(0xC0 | 0x15)])
        var reader = IFOReader(data: data)
        let time = try DVDTime(from: &reader)
        #expect(time.hours == 0)
        #expect(time.minutes == 5)
        #expect(time.seconds == 30)
        #expect(time.frames == 15)
        #expect(time.frameRate == DVDTime.FrameRate.fps30)
    }

    @Test("DVDCommand parses 8 bytes")
    func dvdCommand() throws {
        let data = Data([0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08])
        var reader = IFOReader(data: data)
        let cmd = try DVDCommand(from: &reader)
        #expect(cmd.bytes.0 == 0x01)
        #expect(cmd.bytes.7 == 0x08)
    }

    @Test("DVDCommand equality")
    func dvdCommandEquality() {
        let a = DVDCommand(bytes: (1, 2, 3, 4, 5, 6, 7, 8))
        let b = DVDCommand(bytes: (1, 2, 3, 4, 5, 6, 7, 8))
        let c = DVDCommand(bytes: (1, 2, 3, 4, 5, 6, 7, 9))
        #expect(a == b)
        #expect(a != c)
    }

    @Test("TitleSearchPointer parses 12 bytes")
    func titleSearchPointer() throws {
        var data = Data()
        data.append(0x0C)       // titlePlaybackType
        data.append(0x01)       // numberOfAngles
        data.append(contentsOf: [0x00, 0x05]) // numberOfChapters = 5
        data.append(contentsOf: [0xFF, 0xFF]) // parentalManagementMask
        data.append(0x01)       // vtsNumber
        data.append(0x01)       // vtsTitleNumber
        data.append(contentsOf: [0x00, 0x00, 0x10, 0x00]) // startSector

        var reader = IFOReader(data: data)
        let tsp = try TitleSearchPointer(from: &reader)

        #expect(tsp.titlePlaybackType == 0x0C)
        #expect(tsp.numberOfAngles == 1)
        #expect(tsp.numberOfChapters == 5)
        #expect(tsp.vtsNumber == 1)
        #expect(tsp.vtsTitleNumber == 1)
        #expect(tsp.startSector == 0x1000)
    }

    @Test("PartOfTitle parses 4 bytes")
    func partOfTitle() throws {
        let data = Data([0x00, 0x03, 0x00, 0x01]) // PGC 3, program 1
        var reader = IFOReader(data: data)
        let ptt = try PartOfTitle(from: &reader)
        #expect(ptt.pgcNumber == 3)
        #expect(ptt.programNumber == 1)
    }

    @Test("CellAddress parses correctly")
    func cellAddress() throws {
        var data = Data()
        data.append(contentsOf: [0x00, 0x01])   // vobID = 1
        data.append(0x02)                         // cellID = 2
        data.append(0x00)                         // padding
        data.append(contentsOf: [0x00, 0x00, 0x01, 0x00]) // startSector
        data.append(contentsOf: [0x00, 0x00, 0x02, 0xFF]) // lastSector

        var reader = IFOReader(data: data)
        let cell = try CellAddress(from: &reader)
        #expect(cell.vobID == 1)
        #expect(cell.cellID == 2)
        #expect(cell.startSector == 0x100)
        #expect(cell.lastSector == 0x2FF)
    }

    @Test("VideoAttributes parses MPEG2 NTSC 16:9")
    func videoAttributes() throws {
        // b0: coding=1(MPEG2)<<6 | standard=0(NTSC)<<4 | aspect=3(16:9)<<2 | display=0
        // = 0b01_0_11_00 = 0x4C
        // b1: resolution=0(720x480)<<3 = 0x00
        let data = Data([0x4C, 0x00])
        var reader = IFOReader(data: data)
        let va = try VideoAttributes(from: &reader)
        #expect(va.codingMode == .mpeg2)
        #expect(va.standard == .ntsc)
        #expect(va.aspectRatio == .sixteenByNine)
        #expect(va.lineResolution == .ntsc720x480)
    }
}
