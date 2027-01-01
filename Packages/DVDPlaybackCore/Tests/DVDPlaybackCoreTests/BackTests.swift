import DVDKit
import XCTest
@testable import DVDPlaybackCore

/// Presses random buttons on disc menus, then goes back. DVD_DISCS selects the folder of discs.
final class BackTests: XCTestCase {
    /// What is on screen: a film, or a menu with its button positions.
    private struct Screen: Equatable, CustomStringConvertible {
        var domain: DVDVirtualMachine.Domain
        var buttons: [[Int]]
        var commands: [DVDCommand] = []
        var isFilm: Bool { domain == .title }
        var description: String { isFilm ? "film" : "\(domain) \(buttons.count) buttons at \(buttons.first ?? [])" }
    }

    /// Continue until the film plays or a menu has buttons. Nil if the disc stops or neither appears.
    private static func screen(_ navigator: NativeDVDNavigator) async throws -> Screen? {
        var packs = 0, events = 0
        while packs < 150, events < 60_000 {
            events += 1
            switch try await navigator.nextEvent() {
            case .navPacket:
                packs += 1
                if navigator.domain == .title { return Screen(domain: .title, buttons: []) }
                if let menu = navigator.menuState, !menu.highlights.buttons.isEmpty {
                    return Screen(domain: navigator.domain,
                                  buttons: menu.highlights.buttons.map { [$0.xStart, $0.yStart, $0.xEnd, $0.yEnd] },
                                  commands: menu.highlights.buttons.map(\.command))
                }
                // Some menus start with a minute of animation.
                if packs > 20 { _ = try await navigator.skipOpening() }
            case .stillFrame: try await navigator.stillSkip()
            case .stop: return nil
            default: break
            }
        }
        return nil
    }

    func testBackOnMenus() async throws {
        let testDiscs = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../sample-generator/output").standardizedFileURL
        let root = ProcessInfo.processInfo.environment["DVD_DISCS"].map { URL(fileURLWithPath: $0) } ?? testDiscs
        let discs = ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [])
            .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("VIDEO_TS/VIDEO_TS.IFO").path) }
        try XCTSkipIf(discs.isEmpty, "Run sample-generator/generate_all.sh")
        let reports = try await withThrowingTaskGroup(of: (String, [String]).self) { group in
            for disc in discs { group.addTask { try await Self.walk(disc) } }
            return try await group.reduce(into: [(String, [String])]()) { $0.append($1) }
        }
        for (summary, _) in reports.sorted(by: { $0.0 < $1.0 }) { print(summary) }
        let failures = reports.flatMap(\.1).sorted()
        XCTAssertTrue(failures.isEmpty, "\n" + failures.joined(separator: "\n"))
    }

    private static func walk(_ disc: URL) async throws -> (String, [String]) {
        let name = disc.lastPathComponent
        var failures: [String] = [], presses = 0, returns = 0, deepest = 0
        var random = SystemRandomNumberGenerator()
        for round in 0..<8 {
            let navigator = try await NativeDVDNavigator(provider: FolderProvider(folder: disc.appendingPathComponent("VIDEO_TS")))
            guard var current = try await screen(navigator) else { continue }
            if current.isFilm {
                // Without a menu to open, watch until the disc shows one.
                _ = navigator.goBack()
                // Some discs show their logos before the menu. Going back again must leave.
                for _ in 0..<1500 where current.isFilm && round > 0 {
                    guard let next = try await screen(navigator) else { break }
                    current = next
                }
            }
            var path = [current.description]
            var seen = [current]
            for _ in 0..<5 where !current.isFilm {
                for _ in 0..<Int.random(in: 0...4, using: &random) {
                    try await navigator.send([.up, .down, .left, .right].randomElement(using: &random)!)
                }
                guard let button = navigator.menuState?.selected else {
                    // An arrow key can activate a button.
                    guard let next = try await screen(navigator) else { break }
                    current = next
                    seen.append(next)
                    path.append("arrow -> \(next)")
                    continue
                }
                try await navigator.send(.select)
                presses += 1
                guard let next = try await screen(navigator) else { break }
                path.append("button \(button) -> \(next)")
                // Half of the time, one step back must show the menu again with the same button.
                // Not if the button itself went up, or to another page of the same menu.
                let isDeeper = !seen.contains(next) && next.buttons.count != current.buttons.count
                seen.append(next)
                if isDeeper, Bool.random(using: &random) {
                    let wentBack = navigator.goBack()
                    let after = wentBack ? try await screen(navigator) : nil
                    if after == current {
                        returns += 1
                        if navigator.menuState?.selected != button {
                            failures.append("\(name): button \(navigator.menuState?.selected ?? 0) after Back. \(path)")
                        }
                    } else {
                        path.append("back -> \(after?.description ?? "left the disc") INSTEAD OF \(current)")
                        failures.append("\(name): \(path)")
                        break
                    }
                } else {
                    current = next
                }
            }
            // Back must reach the end, and not go round in circles.
            var backs = 0
            while backs < 12, navigator.goBack() {
                backs += 1
                guard try await screen(navigator) != nil else {
                    failures.append("\(name): nothing on screen after Back. \(path)")
                    break
                }
            }
            if backs == 12 { failures.append("\(name): Back never leaves. \(path)") }
            deepest = max(deepest, backs)
        }
        return ("BACK \(name): \(presses) presses, \(returns) returns, up to \(deepest) levels", failures)
    }
}
