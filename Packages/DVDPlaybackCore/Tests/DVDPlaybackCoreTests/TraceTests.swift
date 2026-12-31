import DVDKit
import XCTest
@testable import DVDPlaybackCore

/// Plays the test discs and compares every sector, button and still with what libdvdnav
/// did in the same situation. See tools/dvdnav-reference.
final class TraceTests: XCTestCase {
    func testMatchesLibdvdnav() async throws {
        // DVD_DISCS selects another folder of discs and traces, such as rips of real discs.
        let testDiscs = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../sample-generator/output").standardizedFileURL
        let discs = ProcessInfo.processInfo.environment["DVD_DISCS"].map { URL(fileURLWithPath: $0) } ?? testDiscs
        let traces = (try? FileManager.default.contentsOfDirectory(
            at: discs.appendingPathComponent("traces"), includingPropertiesForKeys: nil)) ?? []
        try XCTSkipIf(traces.isEmpty, "Run sample-generator/generate_all.sh with libdvdnav installed")

        let failures = try await withThrowingTaskGroup(of: String?.self) { group in
            for file in traces {
                group.addTask { try await Self.compare(file, discs: discs) }
            }
            return try await group.reduce(into: [String]()) { list, failure in
                if let failure { list.append(failure) }
            }.sorted()
        }
        XCTAssertTrue(failures.isEmpty, "\(failures.count) of \(traces.count) traces differ\n" + failures.joined(separator: "\n"))
    }

    /// Returns a description of the first difference, or nil if there is none.
    private static func compare(_ file: URL, discs: URL) async throws -> String? {
        var expected = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)
        let scenario = expected.removeFirst()
        guard expected.count > 5 else { return "\(scenario): empty trace" }
        let words = scenario.split(separator: " ").map(String.init)
        let actual: [String]
        do {
            actual = try await play(discs.appendingPathComponent(words[0] + "/VIDEO_TS"), steps: Array(words[1...]))
        } catch {
            return "\(file.lastPathComponent) \(scenario): \(error)"
        }
        guard actual != expected else { return nil }
        let line = zip(actual, expected).enumerated().first { $1.0 != $1.1 }?.offset ?? min(actual.count, expected.count)
        let start = max(0, line - 3)
        return """
            \(file.lastPathComponent) \(scenario), line \(line + 2)
            expected: \(expected[min(start, expected.count)...].prefix(6))
            actual:   \(actual[min(start, actual.count)...].prefix(6))
            """
    }

    /// Same output as tools/dvdnav-reference/trace.c.
    private static func play(_ folder: URL, steps: [String]) async throws -> [String] {
        let navigator = try await NativeDVDNavigator(
            provider: FolderProvider(folder: folder), isWidescreen: false) // Like libdvdnav
        var steps = steps[...]
        var lines: [String] = []
        var blocks = 0, hash: UInt32 = 2_166_136_261, navs = 0, menus = 0, total = 0, unitEnd = false

        func flush() {
            if blocks > 0 { lines.append("  data \(blocks) " + String(format: "%08x", hash)) }
            blocks = 0
            hash = 2_166_136_261
        }
        func button() -> Int { navigator.menuState?.selected ?? 0 }
        func run(_ name: String) async throws {
            let commands: [String: DVDRemoteCommand] = [
                "up": .up, "down": .down, "left": .left, "right": .right, "select": .select, "menu": .menu]
            let before = button()
            if let command = commands[name] {
                try await navigator.send(command)
            } else if name.hasPrefix("title") {
                navigator.playTitle(Int(name.dropFirst(5))!)
            } else {
                try await navigator.setAngle(Int(name.dropFirst(5))!)
            }
            lines.append("command \(name) button=\(button() == 0 ? before : button())")
            steps.removeFirst()
            navs = 0
            menus = 0
        }

        while total < 200 {
            switch try await navigator.nextEvent() {
            case .navPacket:
                flush()
                let nav = try XCTUnwrap(NavPack(navigator.lastBlockData()))
                lines.append("nav \(navigator.domain) lbn=\(nav.sector) buttons=\(nav.highlights?.buttons.count ?? 0) "
                             + "button=\(button()) audio=\(navigator.audioStreamNumber ?? -1)")
                navs += 1
                unitEnd = nav.isInterleavedUnitEnd
                if nav.highlights != nil { menus += 1 }
                total += 1
            case .block:
                blocks += 1
                for byte in navigator.lastBlockData() { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
                if blocks == 1, let step = steps.first, !step.hasPrefix("still"),
                   !(unitEnd && step.contains(":angle")) {
                    let parts = step.split(separator: ":")
                    let count = step.hasPrefix("menu") ? menus : navs
                    if count >= Int(parts[0].drop(while: \.isLetter))! { try await run(String(parts[1])) }
                }
            case .stillFrame(let seconds):
                flush()
                lines.append("still \(seconds)")
                if seconds != 255 {
                    try await navigator.stillSkip()
                } else if let step = steps.first, step.hasPrefix("still:") {
                    try await run(String(step.dropFirst(6)))
                } else {
                    return lines + ["end"]
                }
            case .stop:
                flush()
                return lines + ["stop"]
            default:
                break
            }
        }
        return lines
    }
}
