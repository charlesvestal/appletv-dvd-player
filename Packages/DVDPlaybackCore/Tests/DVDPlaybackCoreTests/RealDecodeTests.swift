#if os(macOS)
import CryptoKit
import DVDKit
import XCTest
@testable import DVDPlaybackCore

/// Decodes the generated test discs and compares the output with the ffmpeg command line tool.
final class RealDecodeTests: XCTestCase {
    private static let discs = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().appendingPathComponent("../../../../sample-generator/output").standardizedFileURL
    private static let ffmpeg = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }

    // MARK: - Every disc, reading the VOB directly

    func testDisc01() throws { try checkVOB("disc_01_minimal_single_title") }
    func testDisc02() throws { try checkVOB("disc_02_vmg_menu_button") }
    func testDisc03() throws { try checkVOB("disc_03_multi_chapter") }
    func testDisc04AllAudioTracks() throws {
        for track: UInt8 in 0x80...0x82 { try checkVOB("disc_04_multi_audio", audioStreamID: track) }
    }
    func testDisc05() throws { try checkVOB("disc_05_subtitles") }
    func testDisc06() throws { try checkVOB("disc_06_multi_title") }
    func testDisc07() throws { try checkVOB("disc_07_multi_titleset") }
    func testDisc08() throws { try checkVOB("disc_08_pre_post_commands") }
    func testDisc09() throws { try checkVOB("disc_09_gprm_conditional") }
    func testDisc10() throws { try checkVOB("disc_10_multi_angle") }
    func testDisc11() throws { try checkVOB("disc_11_chapter_loop") }
    func testDisc12() throws { try checkVOB("disc_12_pal") }

    // MARK: - Through the navigator, as the app plays it

    func testNavigatorPlaysWholeTitle() async throws {
        let folder = try videoTS("disc_01_minimal_single_title")
        let navigator = try await NativeDVDNavigator(provider: FolderProvider(folder: folder))
        var sectors: [Data] = []
        loop: for _ in 0..<100_000 {
            switch try await navigator.nextEvent() {
            case .block: sectors.append(navigator.lastBlockData())
            case .stop: break loop
            default: break
            }
        }
        let output = try decode(sectors, audioStreamID: 0x80)
        try compareVideo(output.video, with: folder.appendingPathComponent("VTS_01_1.VOB"))
    }

    // MARK: - Helpers

    private struct Output {
        var video: [(md5: String, pts: Int64?)] = []
        var audio: [Float] = []
    }

    private func videoTS(_ disc: String) throws -> URL {
        let url = Self.discs.appendingPathComponent(disc).appendingPathComponent("VIDEO_TS")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: url.path), "Run sample-generator/generate_all.sh")
        try XCTSkipUnless(Self.ffmpeg != nil, "ffmpeg is not installed")
        return url
    }

    private func checkVOB(_ disc: String, audioStreamID: UInt8 = 0x80) throws {
        let vob = try videoTS(disc).appendingPathComponent("VTS_01_1.VOB")
        let data = try Data(contentsOf: vob)
        let sectors = stride(from: 0, to: data.count, by: 2048).map { data[$0..<min($0 + 2048, data.count)] }
        let output = try decode(sectors, audioStreamID: audioStreamID)
        try compareVideo(output.video, with: vob)
        try compareAudio(output.audio, with: vob, audioStreamID: audioStreamID)
    }

    private func decode(_ sectors: [Data], audioStreamID: UInt8) throws -> Output {
        let decoder = try LiveDVDDecoder()
        var output = Output()
        func add(_ video: [VideoFrame], _ audio: [AudioFrame]) {
            for frame in video {
                let md5 = Insecure.MD5.hash(data: frame.data).map { String(format: "%02x", $0) }.joined()
                output.video.append((md5, frame.pts))
            }
            for frame in audio {
                frame.samples.withUnsafeBytes { output.audio += $0.bindMemory(to: Float.self) }
            }
        }
        for sector in sectors {
            let packet = PESDemuxer.demux(sector: sector, audioStreamID: audioStreamID)
            if let video = packet.videoData { add(try decoder.decodeVideo(video, pts: packet.videoPTS), []) }
            if let audio = packet.audioData { add([], try decoder.decodeAudio(audio, pts: packet.audioPTS)) }
        }
        let rest = try decoder.finish()
        add(rest.video, rest.audio)
        return output
    }

    private func compareVideo(_ frames: [(md5: String, pts: Int64?)], with vob: URL) throws {
        let text = String(decoding: try runFFmpeg([
            "-i", vob.path, "-map", "0:v:0", "-fps_mode", "passthrough",
            "-pix_fmt", "nv12", "-f", "framemd5", "-"]), as: UTF8.self)
        let expected = text.split(separator: "\n").filter { !$0.hasPrefix("#") }
            .map { $0.split(separator: ",").last!.trimmingCharacters(in: .whitespaces) }
        XCTAssertFalse(expected.isEmpty)
        XCTAssertEqual(frames.count, expected.count, "video frame count")
        let wrong = zip(frames, expected).enumerated().filter { $0.element.0.md5 != $0.element.1 }.map(\.offset)
        XCTAssertTrue(wrong.isEmpty, "\(wrong.count) frames differ, first at \(wrong.first ?? -1)")
        XCTAssertNotNil(frames.first?.pts, "first frame has no timestamp")
    }

    private func compareAudio(_ samples: [Float], with vob: URL, audioStreamID: UInt8) throws {
        let raw = try runFFmpeg([
            "-i", vob.path, "-map", "0:i:\(audioStreamID)", "-ac", "2", "-f", "f32le", "-"])
        let expected = raw.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        XCTAssertFalse(expected.isEmpty)
        XCTAssertEqual(samples.count, expected.count, "audio sample count")
        let peak = expected.lazy.map(abs).max() ?? 0
        XCTAssertGreaterThan(peak, 0.01, "reference audio is silent")
        let worst = zip(samples, expected).lazy.map { abs($0 - $1) }.max() ?? 0
        XCTAssertLessThan(worst, 0.001, "largest audio sample difference")
    }

    private func runFFmpeg(_ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: Self.ffmpeg!)
        process.arguments = ["-v", "error", "-nostdin"] + arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "ffmpeg failed")
        return data
    }
}
#endif
