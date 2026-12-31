#if os(macOS)
import DVDKit
import XCTest
@testable import DVDNetwork
@testable import DVDPlaybackCore

/// Makes images of a test disc and checks that every file reads back the same.
final class ISOImageTests: XCTestCase {
    private static let disc = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../../../sample-generator/output/disc_05_subtitles").standardizedFileURL

    func testDVDVideoImage() async throws {
        try await check(tool: "/opt/homebrew/bin/mkisofs", ["-quiet", "-dvd-video", "-o"])
    }
    func testISO9660Only() async throws {
        try await check(tool: "/usr/bin/hdiutil", ["makehybrid", "-quiet", "-iso", "-o"])
    }
    func testUDFOnly() async throws {
        try await check(tool: "/usr/bin/hdiutil", ["makehybrid", "-quiet", "-udf", "-udf-version", "1.02", "-o"])
    }

    private func check(tool: String, _ arguments: [String]) async throws {
        let videoTS = Self.disc.appendingPathComponent("VIDEO_TS")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: videoTS.path), "Run sample-generator/generate_all.sh")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: tool), "\(tool) is not installed")
        let image = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".iso")
        defer { try? FileManager.default.removeItem(at: image) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments + [image.path, Self.disc.path]
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)

        let iso = try await ISOImage(source: LocalFile(url: image))
        let original = FolderProvider(folder: videoTS)
        let names = try await original.listFiles().map(\.name).filter { $0.hasPrefix("V") }
        XCTAssertGreaterThan(names.count, 3)
        for name in names {
            let size = try await original.fileSize(name: name)
            let isoSize = try await iso.fileSize(name: name)
            XCTAssertEqual(isoSize, size, name)
            let ours = try await iso.readFile(name: name, offset: 0, length: Int(size))
            let theirs = try await original.readFile(name: name, offset: 0, length: Int(size))
            XCTAssertEqual(ours, theirs, name)
            let middle = try await iso.readFile(name: name, offset: 3000, length: 2500)
            XCTAssertEqual(middle, theirs[3000..<5500], name)
        }
        let navigator = try await NativeDVDNavigator(provider: iso)
        let event = try await navigator.nextEvent()
        XCTAssertNotEqual(event, .stop)
    }

    func testRejectsOtherFiles() async {
        for data in [Data(), Data(count: 2048 * 300), Data((0..<700_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })] {
            do {
                _ = try await ISOImage(source: MemoryFile(data: data))
                XCTFail("Expected an error")
            } catch { XCTAssertEqual(error as? ISOImageError, .noDVD) }
        }
    }
}

final class SMBFilesTests: XCTestCase {
    func testTimeout() async throws {
        let quick = try await withTimeout { 5 }
        XCTAssertEqual(quick, 5)
        do {
            try await withTimeout(.milliseconds(50)) { try await Task.sleep(for: .seconds(20)) }
            XCTFail("Expected an error")
        } catch { XCTAssertEqual((error as? URLError)?.code, .timedOut) }
    }

    /// Servers keep the case of file names, and rips are not always in capitals.
    func testOpensFolders() async throws {
        let share = MemoryShare(files: ["Films/Disc/Video_TS/video_ts.ifo": Data("abcdef".utf8)])
        for path in ["Films/Disc", "Films/Disc/Video_TS", "Films/Disc/Video_TS/video_ts.ifo"] {
            let disc = try await share.openDisc(path)
            let size = try await disc.fileSize(name: "VIDEO_TS.IFO")
            let data = try await disc.readFile(name: "VIDEO_TS.IFO", offset: 2, length: 3)
            XCTAssertEqual(size, 6)
            XCTAssertEqual(data, Data("cde".utf8))
            do {
                _ = try await disc.fileSize(name: "VTS_01_1.VOB")
                XCTFail("Expected an error")
            } catch { XCTAssertEqual(error as? SMBFolderError, .fileNotFound("VTS_01_1.VOB")) }
        }
    }
}

private struct LocalFile: SeekableDataSource {
    let url: URL
    func read(offset: Int64, length: Int) async throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        return try handle.read(upToCount: length) ?? Data()
    }
    func fileSize() async throws -> Int64 { Int64(try Data(contentsOf: url, options: .alwaysMapped).count) }
}

private struct MemoryFile: SeekableDataSource {
    let data: Data
    func read(offset: Int64, length: Int) async throws -> Data { data.dropFirst(Int(offset)).prefix(length) }
    func fileSize() async throws -> Int64 { Int64(data.count) }
}

private struct MemoryShare: SMBFiles {
    let files: [String: Data]
    func list(_ path: String) async throws -> [SMBItem] {
        var items: [SMBItem] = []
        for (name, data) in files where name.hasPrefix(path + "/") {
            let parts = name.dropFirst(path.count + 1).split(separator: "/")
            items.append(SMBItem(name: String(parts[0]), isDirectory: parts.count > 1, size: UInt64(data.count)))
        }
        return items
    }
    func read(_ path: String, offset: UInt64, length: Int) async throws -> Data {
        try XCTUnwrap(files[path]).dropFirst(Int(offset)).prefix(length)
    }
    func size(of path: String) async throws -> UInt64 { UInt64(try XCTUnwrap(files[path]).count) }
}
#endif
