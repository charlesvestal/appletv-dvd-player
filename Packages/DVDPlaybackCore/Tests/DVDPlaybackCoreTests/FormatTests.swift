#if os(macOS)
import DVDKit
import XCTest
@testable import DVDPlaybackCore

/// Makes short clips in the formats that the test discs do not have, and compares our
/// pictures and sound with those of the ffmpeg command line tool.
/// Hands out sectors, and then nothing.
private final class SectorNavigator: PlaybackNavigatorProtocol, @unchecked Sendable {
    private let sectors: [Data]
    private var index = -1
    init(_ sectors: [Data]) { self.sectors = sectors }

    func nextEvent() async throws -> DVDNavigationEvent {
        guard index + 1 < sectors.count else {
            try await Task.sleep(for: .milliseconds(5))
            return .nop
        }
        index += 1
        return NavPack.isNavPack(sectors[index]) ? .navPacket : .block
    }
    func lastBlockData() -> Data { sectors[index] }
    func stillSkip() async throws {}
    func waitSkip() async throws {}
    func send(_ command: DVDRemoteCommand) async throws {}
    func setAngle(_ angle: Int) async throws {}
    func getAngleInfo() async throws -> (current: Int, total: Int) { (1, 1) }
    let isInMenu = true
    let audioStreamID: UInt8? = nil
    let subpictureStream: SubpictureStream? = nil
    let menuState: (highlights: ButtonHighlights, selected: Int)? = nil
}

final class FormatTests: XCTestCase {
    private static let ffmpeg = "/opt/homebrew/bin/ffmpeg"
    private var folder = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: Self.ffmpeg), "ffmpeg is not installed")
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let folder = folder
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
    }

    func testDTS() throws { try checkAudio(["-c:a", "dca", "-strict", "-2", "-b:a", "768k"], id: 0x88, channels: 6) }
    func testAC3Surround() throws { try checkAudio(["-c:a", "ac3", "-b:a", "448k"], id: 0x80, channels: 6) }
    func testLPCM16() throws { try checkAudio(["-c:a", "pcm_dvd", "-sample_fmt", "s16"], id: 0xA0, channels: 2) }
    func testLPCM24() throws { try checkAudio(["-c:a", "pcm_dvd", "-sample_fmt", "s32"], id: 0xA0, channels: 2) }
    func testMP2() throws { try checkAudio(["-c:a", "mp2", "-b:a", "224k"], id: 0xC0, channels: 2) }

    /// Tones that differ per channel, so that swapped channels are noticed.
    private func checkAudio(_ options: [String], id: UInt8, channels: Int) throws {
        let vob = folder.appendingPathComponent("a.vob")
        let tones = (1...channels).map { "0.2*sin(2*PI*\($0 * 220)*t)" }.joined(separator: "|")
        try run(["-f", "lavfi", "-i", "testsrc2=s=720x576:r=25:d=2", "-f", "lavfi", "-i",
                 "aevalsrc=\(tones):s=48000:d=2:c=\(channels == 6 ? "5.1(side)" : "stereo")",
                 "-c:v", "mpeg2video"] + options + ["-f", "dvd", vob.path])

        for output in Set([2, channels]) {
            let frames = try decode(vob, id: id, maxChannels: output).audio
            let ours = frames.flatMap { frame in frame.samples.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) } }
            let raw = try run(["-i", vob.path, "-map", "0:a:0", "-af",
                               "aformat=channel_layouts=\(output == 6 ? "5.1" : "stereo")", "-f", "f32le", "-"])
            let theirs = raw.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            XCTAssertTrue(frames.allSatisfy { $0.channels == output && $0.sampleRate == 48000 })
            XCTAssertGreaterThan(theirs.count, 48000 * output)
            XCTAssertEqual(ours.count, theirs.count, accuracy: 0, "\(output) channels")
            XCTAssertGreaterThan(theirs.lazy.map(abs).max() ?? 0, 0.05)
            XCTAssertLessThan(zip(ours, theirs).lazy.map { abs($0 - $1) }.max() ?? 1, 0.001, "\(output) channels")
            XCTAssertNoThrow(try XCTUnwrap(frames.first).sampleBuffer(at: 0))
            XCTAssertNotNil(frames.first?.pts)
        }
    }

    func testDeinterlacing() throws {
        let vob = folder.appendingPathComponent("i.vob")
        try run(["-f", "lavfi", "-i", "testsrc2=s=720x576:r=50:d=2", "-vf", "tinterlace=interleave_top,setfield=tff",
                 "-c:v", "mpeg2video", "-flags", "+ildct+ilme", "-b:v", "8M", "-f", "dvd", vob.path])
        let frames = try decode(vob, id: 0x80, maxChannels: 2).video
        let reference = try run(["-i", vob.path, "-vf", "bwdif=send_field:deint=interlaced", "-fps_mode", "passthrough",
                                 "-pix_fmt", "nv12", "-f", "rawvideo", "-"])
        let size = 720 * 576 * 3 / 2
        XCTAssertEqual(frames.count, 100)
        XCTAssertEqual(reference.count, frames.count * size)
        for (index, frame) in frames.enumerated() where (index + 1) * size <= reference.count {
            XCTAssertEqual(frame.data, reference[(index * size)..<((index + 1) * size)], "picture \(index)")
        }
        let times = frames.compactMap(\.pts)
        XCTAssertEqual(times.count, 100)
        XCTAssertTrue(zip(times, times.dropFirst()).allSatisfy { $1 - $0 == 1800 }, "50 pictures a second")
        XCTAssertTrue(frames.allSatisfy { $0.duration == 1800 })
    }

    /// A menu can be one picture, followed by VOBUs that only have buttons.
    func testStillMenuPictureAppears() async throws {
        let vob = folder.appendingPathComponent("still.vob")
        try run(["-f", "lavfi", "-i", "testsrc2=s=720x576:r=25", "-frames:v", "1", "-c:v", "mpeg2video", "-f", "dvd", vob.path])
        let picture = try sectors(vob).filter { PESDemuxer.demux(sector: $0).videoData != nil }
        let pts = try XCTUnwrap(picture.lazy.compactMap { PESDemuxer.demux(sector: $0).videoPTS }.first)
        func navPack(_ index: Int64) -> Data {
            var sector = Data(count: 2048)
            sector.replaceSubrange(0..<4, with: [0, 0, 1, 0xBA])
            sector.replaceSubrange(0x26..<0x2D, with: [0, 0, 1, 0xBF, 3, 0xD4, 0])
            sector.replaceSubrange(0x400..<0x407, with: [0, 0, 1, 0xBF, 3, 0xFA, 1])
            for (offset, time) in [(0x39, pts + index * 45000), (0x3D, pts + (index + 1) * 45000)] {
                withUnsafeBytes(of: UInt32(time).bigEndian) { sector.replaceSubrange(offset..<offset + 4, with: $0) }
            }
            return sector
        }
        let output = TestOutput()
        let session = PlaybackSession(navigator: SectorNavigator([navPack(0)] + picture + [navPack(1), navPack(2)]),
                                      decoder: try LiveDVDDecoder(), output: output)
        let playback = Task { try await session.start() }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertGreaterThan(output.videoCount, 0)
        XCTAssertEqual(output.lateCount, 0)
        session.stop()
        try await playback.value
    }

    /// The shape of the picture can change without a change of size.
    func testAspectRatio() throws {
        let decoder = try LiveDVDDecoder()
        var frames: [VideoFrame] = []
        for (index, (size, aspect)) in [("720x576", "4:3"), ("720x576", "16:9"), ("720x576", "4:3")].enumerated() {
            let vob = folder.appendingPathComponent("aspect\(index).vob")
            try run(["-f", "lavfi", "-i", "testsrc2=s=\(size):r=25", "-frames:v", "5", "-vf", "setfield=tff", "-aspect", aspect,
                     "-c:v", "mpeg2video", "-flags", "+ildct+ilme", "-f", "dvd", vob.path])
            for sector in try sectors(vob) {
                let packet = PESDemuxer.demux(sector: sector)
                if let data = packet.videoData { frames += try decoder.decodeVideo(data, pts: packet.videoPTS) }
            }
        }
        frames += try decoder.finish().video
        let shapes = frames.map { Double($0.width * $0.pixelAspect.width) / Double($0.height * $0.pixelAspect.height) }
        // 5 pictures of 2 fields each. The codec drops the last picture before a change.
        XCTAssertEqual(shapes.count, 8 + 8 + 10)
        for (index, shape) in shapes.enumerated() {
            XCTAssertEqual(shape, (8..<16).contains(index) ? 16.0 / 9 : 4.0 / 3, accuracy: 0.001, "picture \(index)")
        }
    }

    /// A still menu can be one interlaced picture. The picture size can change between menus.
    func testSinglePictureAndSizeChange() throws {
        var clips: [URL] = []
        for (name, size) in [("a", "720x576"), ("b", "352x288")] {
            let vob = folder.appendingPathComponent("\(name).vob")
            try run(["-f", "lavfi", "-i", "testsrc2=s=\(size):r=25", "-frames:v", "1", "-vf", "setfield=tff",
                     "-c:v", "mpeg2video", "-flags", "+ildct+ilme", "-f", "dvd", vob.path])
            clips.append(vob)
        }
        let decoder = try LiveDVDDecoder()
        for (vob, width) in zip(clips, [720, 352]) {
            var frames: [VideoFrame] = []
            for sector in try sectors(vob) {
                let packet = PESDemuxer.demux(sector: sector)
                if let data = packet.videoData { frames += try decoder.decodeVideo(data, pts: packet.videoPTS) }
            }
            frames += try decoder.finish().video
            XCTAssertEqual(frames.map(\.width), [width, width])
            XCTAssertEqual(try XCTUnwrap(frames[1].pts) - XCTUnwrap(frames[0].pts), 1800)
        }
        // Without a pause in between. The codec drops the last picture of the old size.
        var frames: [VideoFrame] = []
        for (index, size) in ["720x576", "352x288"].enumerated() {
            let vob = folder.appendingPathComponent("long\(index).vob")
            try run(["-f", "lavfi", "-i", "testsrc2=s=\(size):r=25", "-frames:v", "10", "-vf", "setfield=tff",
                     "-c:v", "mpeg2video", "-flags", "+ildct+ilme", "-f", "dvd", vob.path])
            for sector in try sectors(vob) {
                let packet = PESDemuxer.demux(sector: sector)
                if let data = packet.videoData { frames += try decoder.decodeVideo(data, pts: packet.videoPTS) }
            }
        }
        frames += try decoder.finish().video
        let widths = frames.map(\.width)
        XCTAssertEqual(widths, widths.sorted(by: >))
        XCTAssertGreaterThanOrEqual(widths.filter { $0 == 720 }.count, 18)
        XCTAssertEqual(widths.filter { $0 == 352 }.count, 20)
    }

    // MARK: - Helpers

    private func sectors(_ vob: URL) throws -> [Data] {
        let data = try Data(contentsOf: vob)
        return stride(from: 0, to: data.count, by: 2048).map { data[$0..<min($0 + 2048, data.count)] }
    }

    private func decode(_ vob: URL, id: UInt8, maxChannels: Int) throws -> (video: [VideoFrame], audio: [AudioFrame]) {
        let decoder = try LiveDVDDecoder(maxAudioChannels: maxChannels)
        try decoder.startAudio(AudioCodec(streamID: id))
        var video: [VideoFrame] = [], audio: [AudioFrame] = []
        for sector in try sectors(vob) {
            let packet = PESDemuxer.demux(sector: sector, audioStreamID: id)
            if let data = packet.videoData { video += try decoder.decodeVideo(data, pts: packet.videoPTS) }
            if let data = packet.audioData { audio += try decoder.decodeAudio(data, pts: packet.audioPTS) }
        }
        let rest = try decoder.finish()
        return (video + rest.video, audio + rest.audio)
    }

    @discardableResult
    private func run(_ arguments: [String]) throws -> Data {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: Self.ffmpeg)
        process.arguments = ["-v", "error", "-nostdin", "-y"] + arguments
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "ffmpeg \(arguments)")
        return data
    }
}
#endif
