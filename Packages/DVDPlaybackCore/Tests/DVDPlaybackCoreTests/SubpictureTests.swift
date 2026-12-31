#if os(macOS)
import DVDKit
import XCTest
@testable import DVDPlaybackCore

/// Compares decoded subtitles and menu overlays with ffmpeg.
final class SubpictureTests: XCTestCase {
    /// 0x00YYCrCb. Every entry is different, so a wrong colour index shows.
    private static let palette = (0..<16).map { (i: UInt32) -> UInt32 in
        let y = 40 + i * 12, cr = 90 + i * 5, cb = 165 - i * 5
        return y << 16 | cr << 8 | cb
    }

    func testMatchesFFmpeg() throws {
        let ffmpeg = "/opt/homebrew/bin/ffmpeg"
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: ffmpeg), "ffmpeg is not installed")
        let testDiscs = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../sample-generator/output").standardizedFileURL
        // DVD_DISCS checks the subtitles of other discs. Most menu overlays are invisible
        // until a button is highlighted, so they cannot be compared.
        let other = ProcessInfo.processInfo.environment["DVD_DISCS"].map { URL(fileURLWithPath: $0) }
        var files: [(URL, UInt8)] = []
        if let other {
            for disc in try FileManager.default.contentsOfDirectory(atPath: other.path).sorted() where disc != "traces" {
                let folder = other.appendingPathComponent(disc + "/VIDEO_TS")
                for number in 1...10 {
                    files.append((folder.appendingPathComponent(String(format: "VTS_%02d_1.VOB", number)), 0x20))
                }
            }
        } else {
            files = [
                (testDiscs.appendingPathComponent("disc_05_subtitles/VIDEO_TS/VTS_01_1.VOB"), 0x20),
                (testDiscs.appendingPathComponent("disc_05_subtitles/VIDEO_TS/VTS_01_1.VOB"), 0x21),
                (testDiscs.appendingPathComponent("disc_13_menus/VIDEO_TS/VTS_01_0.VOB"), 0x20),
            ]
        }
        files = files.filter { FileManager.default.fileExists(atPath: $0.0.path) }
        try XCTSkipIf(files.isEmpty, "Run sample-generator/generate_all.sh")

        // ffmpeg misses subtitle streams that start late, so give it a file with only those packets.
        let sample = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).vob")
        defer { try? FileManager.default.removeItem(at: sample) }
        var compared = 0
        for (file, stream) in files {
            let (pictures, height) = try decode(file, stream: stream, sample: sample)
            guard !pictures.isEmpty else {
                XCTAssertNotNil(other, "\(file.path) has no subpictures")
                continue
            }
            let reference = try referenceImages(ffmpeg, sample, stream: stream, height: height)
            for picture in pictures {
                let ours = SubpictureRenderer.render(picture, palette: Self.palette, button: nil, colors: nil,
                                                     width: 720, height: height)
                // A menu overlay can be invisible until a button is highlighted.
                guard ours.contains(where: { $0 != 0 }) else { continue }
                compared += 1
                XCTAssertTrue(reference.contains { matches(ours, $0) },
                              "\(file.path) \(picture.width)x\(picture.height) at \(picture.x),\(picture.y)")
            }
        }
        print("Compared \(compared) subpictures in \(files.count) files")
        XCTAssertGreaterThan(compared, 1)
    }

    private static let limit = 40_000_000

    private func decode(_ file: URL, stream: UInt8, sample: URL) throws -> ([Subpicture], height: Int) {
        let handle = try FileHandle(forReadingFrom: file)
        let data = try handle.read(upToCount: Self.limit) ?? Data()
        var decoder = SubpictureDecoder(), pictures: [Subpicture] = []
        let video = try LiveDVDDecoder()
        var height: Int?
        var packets = Data()
        for start in stride(from: 0, to: data.count - 2047, by: 2048) {
            let packet = PESDemuxer.demux(sector: data[start..<(start + 2048)], subpictureStreamID: stream)
            if height == nil, let bytes = packet.videoData {
                height = try video.decodeVideo(bytes, pts: packet.videoPTS).first?.height
            }
            guard let bytes = packet.subpictureData else { continue }
            packets += data[start..<(start + 2048)]
            guard let unit = decoder.decode(bytes, pts: packet.subpicturePTS) else { continue }
            // ffmpeg shows only the first picture of a unit
            if let picture = unit.events.lazy.compactMap(\.subpicture).first, !pictures.contains(picture) {
                pictures.append(picture)
            }
        }
        try packets.write(to: sample)
        return (Array(pictures.prefix(12)), try height ?? video.finish().video.first?.height ?? 480)
    }

    /// Different overlay images that ffmpeg draws, as RGBA without premultiplied alpha.
    private func referenceImages(_ ffmpeg: String, _ file: URL, stream: UInt8, height: Int) throws -> [[UInt8]] {
        let palette = Self.palette.map { entry -> String in
            let (r, g, b) = SubpictureRenderer.rgb(entry)
            return [r, g, b].map { String(format: "%02x", Int(min(max($0, 0), 255).rounded())) }.joined()
        }.joined(separator: ",")
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = [
            "-v", "fatal", "-nostdin",
            "-palette", palette, "-canvas_size", "720x\(height)",
            "-i", file.path,
            "-filter_complex", "[0:i:\(stream)]format=rgba[o]", "-map", "[o]",
            "-fps_mode", "passthrough", "-f", "rawvideo", "-"]
        process.standardOutput = pipe
        try process.run()
        var images: [[UInt8]] = []
        let size = 720 * height * 4
        while let data = try pipe.fileHandleForReading.read(upToCount: size), data.count == size {
            let image = [UInt8](data)
            if !images.contains(image) { images.append(image) }
        }
        process.waitUntilExit()
        return images
    }

    private func matches(_ ours: [UInt8], _ reference: [UInt8]) -> Bool {
        for pixel in stride(from: 0, to: ours.count, by: 4) {
            let alpha = Int(reference[pixel + 3])
            if ours[pixel + 3] != alpha { return false }
            for i in pixel..<(pixel + 3) where abs(Int(ours[i]) - Int(reference[i]) * alpha / 255) > 2 { return false }
        }
        return true
    }
}
#endif
