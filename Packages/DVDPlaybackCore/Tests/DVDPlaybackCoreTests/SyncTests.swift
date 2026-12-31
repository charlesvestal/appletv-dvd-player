#if os(macOS)
import AVFoundation
import XCTest
@testable import DVDPlaybackCore

/// Checks picture and sound timing against ffprobe, and the real output against its clock.
final class SyncTests: XCTestCase {
    private func folder(_ disc: String) throws -> URL {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../sample-generator/output/\(disc)/VIDEO_TS").standardizedFileURL
        try XCTSkipUnless(FileManager.default.fileExists(atPath: url.path), "Run sample-generator/generate_all.sh")
        return url
    }

    func testPictureAndSoundTimesMatchFFprobe() async throws {
        let ffprobe = "/opt/homebrew/bin/ffprobe"
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: ffprobe), "ffprobe is not installed")
        let folder = try folder("disc_12_pal")
        let output = TestOutput(speed: 8)
        let session = PlaybackSession(navigator: try await NativeDVDNavigator(provider: FolderProvider(folder: folder)),
                                      decoder: try LiveDVDDecoder(), output: output)
        try await session.start()

        func reference(_ stream: String) throws -> [Double?] {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: ffprobe)
            process.arguments = ["-v", "error", "-select_streams", stream, "-show_entries",
                                 "frame=best_effort_timestamp_time", "-of", "csv=p=0",
                                 folder.appendingPathComponent("VTS_01_1.VOB").path]
            process.standardOutput = pipe
            try process.run()
            let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            // ffprobe prints N/A for the last picture.
            return text.split(whereSeparator: { $0 == "\n" || $0 == "," }).map { Double($0) }
        }
        let video = try reference("v:0"), audio = try reference("a:0")
        XCTAssertEqual(output.videoCount, video.count)
        XCTAssertEqual(output.audioCount, audio.count)
        let start = try XCTUnwrap(video[0]) - Double(output.videoTimes[0]) / 90_000
        for (name, times, expected) in [("video", output.videoTimes, video), ("audio", output.audioTimes, audio)] {
            let worst = zip(times, expected).compactMap { time, expected in
                expected.map { abs(Double(time) / 90_000 + start - $0) }
            }.max() ?? 1
            XCTAssertLessThan(worst, 0.002, "\(name) timing")
        }
        XCTAssertEqual(output.lateCount, 0)
    }

    /// Plays through AVFoundation, silently, and checks that the clock keeps real time.
    @MainActor
    func testRealOutputKeepsTime() async throws {
        let output = SampleBufferOutput(volume: 0)
        let session = PlaybackSession(
            navigator: try await NativeDVDNavigator(provider: FolderProvider(folder: try folder("disc_12_pal"))),
            decoder: try LiveDVDDecoder(), output: output)
        let playback = Task.detached { try await session.start() }
        while output.time <= 0 { try await Task.sleep(for: .milliseconds(5)) }
        let start = (clock: ContinuousClock.now, media: output.time)
        try await Task.sleep(for: .seconds(2))
        let media = Double(output.time - start.media) / 90_000
        let real = Double(start.clock.duration(to: .now).components.attoseconds) / 1e18
            + Double(start.clock.duration(to: .now).components.seconds)
        XCTAssertEqual(media, real, accuracy: 0.05)
        XCTAssertNotEqual(output.layer.sampleBufferRenderer.status, .failed)
        session.stop()
        try await playback.value
    }
}
#endif
