import Foundation
import Testing
@testable import DVDKit

@Suite("Subpictures")
struct SubpictureTests {
    /// 8x2 picture. The top line has codes of 1, 2 and 4 units: one pixel of value 1, four of
    /// value 2, then value 3 to the end. The bottom line is one run.
    @Test func decodesRunLengthsColorsAndTimes() throws {
        var bytes: [UInt8] = [0, 0, 0, 0]
        bytes += [0x51, 0x20, 0x00, 0x30] // 5, 12, 0003, padding
        let bottom = bytes.count
        bytes += [0x00, 0x02]
        let control = bytes.count
        let commands: [UInt8] = [0x03, 0x32, 0x10, 0x04, 0xFE, 0xD0,
                                 0x05, 0x01, 0x00, 0x17, 0x02, 0x00, 0x21, // x 16-23, y 32-33
                                 0x06, 0, 4, 0, UInt8(bottom), 0x01, 0xFF]
        let second = control + 4 + commands.count
        bytes += [0, 0, 0, UInt8(second)] + commands
        bytes += [0, 9, 0, UInt8(second), 0x02, 0xFF]
        bytes[1] = UInt8(bytes.count)
        bytes[3] = UInt8(control)

        var decoder = SubpictureDecoder()
        #expect(decoder.decode(Data(bytes.prefix(10)), pts: 5000) == nil)
        let decoded = decoder.decode(Data(bytes.dropFirst(10)), pts: nil)
        let result = try #require(decoded)
        #expect(result.pts == 5000)
        let delays: [Int64] = [0, 9 * 1024]
        #expect(result.events.map(\.delay) == delays)
        #expect(result.events[1].subpicture == nil)
        let picture = try #require(result.events[0].subpicture)
        #expect(picture.x == 16 && picture.y == 32)
        #expect(picture.width == 8 && picture.height == 2)
        #expect(picture.colors == 0x3210_FED0)
        let expected: [UInt8] = [1, 2, 2, 2, 2, 3, 3, 3, 2, 2, 2, 2, 2, 2, 2, 2]
        #expect(picture.pixels == expected)
    }
}
