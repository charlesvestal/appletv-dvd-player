import DVDKit
import XCTest
@testable import DVDPlaybackCore

/// Seeking and bookmarks. DVD_DISCS selects the folder of discs, such as rips of real discs.
final class SeekTests: XCTestCase {
    private static func discs() throws -> [URL] {
        let testDiscs = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../sample-generator/output").standardizedFileURL
        let root = ProcessInfo.processInfo.environment["DVD_DISCS"].map { URL(fileURLWithPath: $0) } ?? testDiscs
        let discs = ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [])
            .map { $0.appendingPathComponent("VIDEO_TS") }
            .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("VIDEO_TS.IFO").path) }
        try XCTSkipIf(discs.isEmpty, "Run sample-generator/generate_all.sh")
        return discs
    }

    private static func advance(_ navigator: NativeDVDNavigator) async throws -> Bool {
        for _ in 0..<5000 {
            switch try await navigator.nextEvent() {
            case .navPacket: return true
            case .stop: return false
            case .stillFrame: try await navigator.stillSkip()
            default: break
            }
        }
        return false
    }

    /// Coming back to the app reads the picture on screen again, and changes nothing else.
    func testReplay() async throws {
        for disc in try Self.discs() {
            let name = disc.deletingLastPathComponent().lastPathComponent
            let navigator = try await NativeDVDNavigator(provider: FolderProvider(folder: disc))
            var menus = 0, films = 0
            for _ in 0..<60 {
                guard try await Self.advance(navigator) else { break }
                let options = navigator.options, menu = navigator.menuState, block = navigator.lastBlockData()
                let bookmark = navigator.bookmark
                navigator.replay(at: bookmark)
                guard case .hopChannel = try await navigator.nextEvent() else { XCTFail("\(name): no jump"); break }
                // Until the same place comes again.
                var found = false
                while !found, try await Self.advance(navigator) {
                    found = navigator.lastBlockData() == block
                    if bookmark != nil { break }
                }
                XCTAssertTrue(found, name)
                XCTAssertEqual(navigator.options, options, name)
                XCTAssertEqual(navigator.menuState?.selected, menu?.selected, name)
                if options.isInMenu { menus += 1 } else { films += 1 }
            }
            print("REPLAY \(name): \(menus) in menus, \(films) in films")
        }
    }

    func testSeekAndBookmark() async throws {
        let results = try await withThrowingTaskGroup(of: [String].self) { group in
            for disc in try Self.discs() { group.addTask { try await Self.check(disc) } }
            return try await group.reduce(into: []) { $0 += $1 }
        }
        for line in results.sorted() { print("SEEK", line) }
        XCTAssertTrue(results.allSatisfy { !$0.contains("WRONG") }, results.filter { $0.contains("WRONG") }.joined(separator: "\n"))
    }

    private static func check(_ disc: URL) async throws -> [String] {
        let name = disc.deletingLastPathComponent().lastPathComponent
        let provider = FolderProvider(folder: disc)
        let info = try await DVDDiscLoader.load(provider: provider)
        // The longest title.
        var best = (title: 0, duration: 0.0)
        for (index, title) in info.vmg.titleSearchPointers.enumerated() {
            let vts = info.vtsList[Int(title.vtsNumber) - 1]
            guard let part = vts.partOfTitleSearchTable[Int(title.vtsTitleNumber) - 1].first else { continue }
            let duration = vts.pgcInfoTable[Int(part.pgcNumber) - 1].playbackTime.totalSeconds
            if duration > best.duration { best = (index + 1, duration) }
        }
        guard best.title > 0 else { return ["\(name): no film"] }
        var worst = 0.0, lines: [String] = []
        for angle in 1...2 {
            let navigator = try await NativeDVDNavigator(provider: provider)
            navigator.playTitle(best.title)
            guard try await advance(navigator) else { return ["\(name): WRONG, title \(best.title) stops"] }
            guard angle <= navigator.options.angleCount else { continue }
            try await navigator.setAngle(angle)
            // Shorter than in the index if that counts every angle.
            best.duration = navigator.position?.duration ?? best.duration
            for part in [0.5, 0.9, 0.1, 0.11, 0.105, 0.0, 0.7, 0.33] {
                let target = best.duration * part
                guard try await navigator.seek(to: target), try await advance(navigator), let position = navigator.position else {
                    lines.append("\(name): WRONG, cannot go to \(target)")
                    continue
                }
                let error = abs(position.elapsed - target)
                worst = max(worst, error)
                if error > 1.5 { lines.append("\(name): WRONG, \(position.elapsed) instead of \(target) of \(best.duration), angle \(angle)") }
            }
            // Another navigator continues at the same place.
            let bookmark = try XCTUnwrap(navigator.bookmark), place = navigator.position?.elapsed ?? -1
            let copy = try JSONDecoder().decode(DVDBookmark.self, from: JSONEncoder().encode(bookmark))
            let other = try await NativeDVDNavigator(provider: provider)
            if !other.open(copy) { lines.append("\(name): WRONG, bookmark not accepted") }
            _ = try await advance(other)
            if abs((other.position?.elapsed ?? -9) - place) > 0.01 || other.lastBlockData() != navigator.lastBlockData()
                || other.options != navigator.options {
                lines.append("\(name): WRONG, bookmark at \(place) continues at \(other.position?.elapsed ?? -9)")
            }
        }
        return lines + [String(format: "%@: title %d, %.0f s, worst error %.2f s", name, best.title, best.duration, worst)]
    }

    /// The time on the bar follows the picture, also after a jump.
    func testPlaceDuringPlayback() async throws {
        let disc = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../sample-generator/output/disc_03_multi_chapter/VIDEO_TS").standardizedFileURL
        try XCTSkipUnless(FileManager.default.fileExists(atPath: disc.path), "Run sample-generator/generate_all.sh")
        let navigator = try await NativeDVDNavigator(provider: FolderProvider(folder: disc))
        navigator.playTitle(1)
        let session = PlaybackSession(navigator: navigator, decoder: try LiveDVDDecoder(), output: TestOutput())
        let playback = Task { try await session.start() }
        try await Task.sleep(for: .seconds(1.5))
        let first = try XCTUnwrap(session.place)
        XCTAssertEqual(first.elapsed, 1.3, accuracy: 0.5)
        XCTAssertEqual(first.duration, 9, accuracy: 0.5)
        XCTAssertNotNil(first.bookmark)
        XCTAssertFalse(session.isWaiting)

        let went = try await session.seek(to: 6)
        XCTAssertTrue(went)
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(try XCTUnwrap(session.place).elapsed, 6.4, accuracy: 1.2)
        session.setPaused(true)
        try await Task.sleep(for: .milliseconds(200))
        let paused = session.place?.elapsed
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(session.place?.elapsed, paused)
        session.stop()
        try await playback.value
    }

    func testBookmarkOfAnotherDisc() async throws {
        let discs = try Self.discs()
        let navigator = try await NativeDVDNavigator(provider: FolderProvider(folder: discs[0]))
        for (vts, sector) in [(98, 0), (0, 4_000_000_000)] {
            let zeros = { (count: Int) in Array(repeating: 0, count: count) }
            let json: [String: Any] = ["vtsIndex": vts, "pgcIndex": 0, "cellIndex": 0, "sector": sector,
                                       "gprm": zeros(16), "sprm": zeros(24)]
            let bookmark = try JSONDecoder().decode(DVDBookmark.self, from: JSONSerialization.data(withJSONObject: json))
            XCTAssertFalse(navigator.open(bookmark))
        }
    }
}
