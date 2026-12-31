import Foundation

/// A subtitle or menu overlay: a bitmap with four pixel values, and the colours for them.
public struct Subpicture: Sendable, Equatable {
    /// Position in video pixels.
    public var x = 0, y = 0, width = 0, height = 0
    /// Pixel values 0-3, row by row.
    public var pixels: [UInt8] = []
    /// Four palette indexes (bits 31-16) and four contrast values (bits 15-0), for pixel
    /// values 3, 2, 1, 0. Same layout as `HighlightColors`.
    public var colors: UInt32 = 0
    /// Show this even when subtitles are off.
    public var isForced = false

    public init() {}
}

/// A change of what the overlay shows. A nil subpicture clears it.
public struct SubpictureEvent: Sendable, Equatable {
    /// 90 kHz time after the timestamp of the packet.
    public var delay: Int64
    public var subpicture: Subpicture?
}

/// Collects the pieces of subpicture units (SPU) and decodes them.
public struct SubpictureDecoder {
    private var buffer = Data()
    private var pts: Int64?

    public init() {}

    public mutating func reset() {
        buffer = Data()
        pts = nil
    }

    /// Add the payload of one packet. Returns the events of a unit when it is complete.
    public mutating func decode(_ data: Data, pts newPTS: Int64?) -> (pts: Int64, events: [SubpictureEvent])? {
        // A timestamp marks the start of a unit, so an unfinished one before it is lost.
        if let newPTS {
            buffer = Data()
            pts = newPTS
        }
        guard let start = pts else { return nil }
        buffer.append(data)
        guard buffer.count >= 4 else { return nil }
        let size = Int(buffer[0]) << 8 | Int(buffer[1])
        guard buffer.count >= size else { return nil }
        let unit = [UInt8](buffer.prefix(size))
        reset()
        return (start, Self.parse(unit))
    }

    /// Decode a complete unit.
    static func parse(_ unit: [UInt8]) -> [SubpictureEvent] {
        func u16(_ at: Int) -> Int { at + 1 < unit.count ? Int(unit[at]) << 8 | Int(unit[at + 1]) : 0 }
        var events: [SubpictureEvent] = []
        var picture = Subpicture()
        var fields = (top: 0, bottom: 0)
        var isVisible = false
        var sequence = u16(2)

        while sequence + 4 <= unit.count {
            let delay = Int64(u16(sequence)) * 1024
            let next = u16(sequence + 2)
            var at = sequence + 4
            var needsDecoding = false
            commands: while at < unit.count {
                let command = unit[at]
                at += 1
                switch command {
                case 0x00:
                    picture.isForced = true
                    isVisible = true
                case 0x01:
                    isVisible = true
                case 0x02:
                    isVisible = false
                case 0x03:
                    picture.colors = picture.colors & 0xFFFF | UInt32(u16(at)) << 16
                    at += 2
                case 0x04:
                    picture.colors = picture.colors & 0xFFFF_0000 | UInt32(u16(at))
                    at += 2
                case 0x05:
                    guard at + 6 <= unit.count else { break commands }
                    let b = unit[at..<(at + 6)].map(Int.init)
                    picture.x = b[0] << 4 | b[1] >> 4
                    picture.y = b[3] << 4 | b[4] >> 4
                    picture.height = max(0, ((b[4] & 15) << 8 | b[5]) - picture.y + 1)
                    picture.width = max(0, ((b[1] & 15) << 8 | b[2]) - picture.x + 1)
                    needsDecoding = true
                    at += 6
                case 0x06:
                    fields = (u16(at), u16(at + 2))
                    needsDecoding = true
                    at += 4
                case 0x07: // Colour changes within the picture. Rare, not supported.
                    at += max(2, u16(at))
                default: // 0xFF ends the sequence
                    break commands
                }
            }
            if needsDecoding { picture.pixels = decodePixels(unit, picture, fields) }
            events.append(SubpictureEvent(delay: delay, subpicture: isVisible ? picture : nil))
            guard next > sequence else { break }
            sequence = next
        }
        return events
    }

    /// Run-length data in units of 4 bits. Even and odd lines are stored separately.
    private static func decodePixels(_ unit: [UInt8], _ picture: Subpicture,
                                     _ fields: (top: Int, bottom: Int)) -> [UInt8] {
        let width = picture.width, height = picture.height
        var pixels = [UInt8](repeating: 0, count: width * height)
        for (parity, start) in [fields.top, fields.bottom].enumerated() {
            var nibble = start * 2
            func next() -> Int {
                defer { nibble += 1 }
                guard nibble / 2 < unit.count else { return 0 }
                return Int(nibble % 2 == 0 ? unit[nibble / 2] >> 4 : unit[nibble / 2] & 15)
            }
            for row in stride(from: parity, to: height, by: 2) {
                guard nibble / 2 < unit.count else { break }
                var x = 0
                while x < width {
                    // A code has 1 to 4 units. It goes on while its value is below 4, 16 and 64.
                    var code = next()
                    for limit in [0x4, 0x10, 0x40] {
                        guard code < limit else { break }
                        code = code << 4 | next()
                    }
                    // Length 0 means to the end of the line.
                    let length = code >> 2 == 0 ? width - x : min(code >> 2, width - x)
                    if code & 3 != 0 {
                        for i in 0..<length { pixels[row * width + x + i] = UInt8(code & 3) }
                    }
                    x += length
                }
                nibble += nibble % 2 // Lines start on a whole byte
            }
        }
        return pixels
    }
}

public enum SubpictureRenderer {
    /// Draw the overlay as premultiplied RGBA for a whole video frame.
    /// The highlighted button recolours the pixels inside it.
    public static func render(_ picture: Subpicture, palette: [UInt32], button: DVDButton?,
                              colors: UInt32?, width: Int, height: Int) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: width * height * 4)
        guard picture.pixels.count == picture.width * picture.height else { return output }
        let normal = table(picture.colors, palette), highlighted = colors.map { table($0, palette) }
        for row in 0..<picture.height where picture.y + row < height {
            let y = picture.y + row
            for column in 0..<picture.width where picture.x + column < width {
                let x = picture.x + column
                var entry = normal
                if let highlighted, let button, x >= button.xStart, x <= button.xEnd,
                   y >= button.yStart, y <= button.yEnd {
                    entry = highlighted
                }
                let color = entry[Int(picture.pixels[row * picture.width + column])]
                let at = (y * width + x) * 4
                output[at] = color.0
                output[at + 1] = color.1
                output[at + 2] = color.2
                output[at + 3] = color.3
            }
        }
        return output
    }

    /// RGBA for pixel values 0-3.
    private static func table(_ colors: UInt32, _ palette: [UInt32]) -> [(UInt8, UInt8, UInt8, UInt8)] {
        (0..<4).map { value in
            let index = Int(colors >> (16 + 4 * value)) & 15, contrast = Double(colors >> (4 * value) & 15) / 15
            let (r, g, b) = rgb(palette.indices.contains(index) ? palette[index] : 0)
            func scale(_ component: Double) -> UInt8 { UInt8((min(max(component, 0), 255) * contrast).rounded()) }
            return (scale(r), scale(g), scale(b), UInt8((contrast * 255).rounded()))
        }
    }

    /// Palette entries are 0x00YYCrCb in BT.601 video range.
    public static func rgb(_ entry: UInt32) -> (Double, Double, Double) {
        let y = 1.164 * (Double(entry >> 16 & 255) - 16)
        let cr = Double(entry >> 8 & 255) - 128, cb = Double(entry & 255) - 128
        return (y + 1.596 * cr, y - 0.813 * cr - 0.392 * cb, y + 2.017 * cb)
    }
}
