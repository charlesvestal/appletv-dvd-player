import DVDKit
import XCTest
@testable import DVDPlaybackCore

/// Menus that start with a part without buttons. DVD_DISCS selects the folder of discs.
final class OpeningTests: XCTestCase {
    private struct Arrival: Equatable {
        var domain: DVDVirtualMachine.Domain
        var buttons: [DVDButton]
    }

    /// Play until a menu has buttons. Nil if none appears.
    private static func firstMenu(_ disc: URL, skips: Bool) async throws -> (arrival: Arrival, packs: Int, skips: Int, canResume: Bool)? {
        let navigator = try await NativeDVDNavigator(provider: FolderProvider(folder: disc))
        var packs = 0, count = 0
        while packs < 1500 {
            switch try await navigator.nextEvent() {
            case .navPacket:
                packs += 1
                if navigator.isInMenu, let menu = navigator.menuState {
                    return (Arrival(domain: navigator.domain, buttons: menu.highlights.buttons), packs, count, navigator.options.canResume)
                }
                if skips, navigator.options.isInOpening, try await navigator.skipOpening() { count += 1 }
            case .stillFrame: try await navigator.stillSkip()
            case .stop: return nil
            default: break
            }
        }
        return nil
    }

    func testSkippingReachesTheSameMenu() async throws {
        let testDiscs = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../sample-generator/output").standardizedFileURL
        let root = ProcessInfo.processInfo.environment["DVD_DISCS"].map { URL(fileURLWithPath: $0) } ?? testDiscs
        let discs = ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [])
            .map { $0.appendingPathComponent("VIDEO_TS") }
            .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("VIDEO_TS.IFO").path) }
        try XCTSkipIf(discs.isEmpty, "Run sample-generator/generate_all.sh")
        for disc in discs {
            let name = disc.deletingLastPathComponent().lastPathComponent
            guard let played = try await Self.firstMenu(disc, skips: false) else { continue }
            let skipped = try await Self.firstMenu(disc, skips: true)
            XCTAssertEqual(skipped?.arrival, played.arrival, name)
            // The viewer has not left a film yet, so Play must not go back to a logo.
            XCTAssertFalse(played.canResume, name)
            print("OPENING \(name): \(played.packs) packs, \(skipped?.packs ?? 0) with \(skipped?.skips ?? 0) skips")
        }
    }

    /// A button on the first screen of this disc starts a menu with an opening of 80 seconds.
    func testOpeningAfterAButton() async throws {
        guard let root = ProcessInfo.processInfo.environment["DVD_DISCS"] else { throw XCTSkip("Needs a real disc") }
        let disc = URL(fileURLWithPath: root).appendingPathComponent("gorillaz/VIDEO_TS")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: disc.path), "Needs the disc Gorillaz, Phase One")
        let navigator = try await NativeDVDNavigator(provider: FolderProvider(folder: disc))
        func advance(until done: (DiscOptions) -> Bool) async throws -> Int? {
            var packs = 0
            while packs < 400 {
                switch try await navigator.nextEvent() {
                case .navPacket:
                    if done(navigator.options) { return packs }
                    packs += 1
                case .stillFrame: try await navigator.stillSkip()
                case .stop: return nil
                default: break
                }
            }
            return nil
        }
        let first = try await advance { $0.hasButtons }
        XCTAssertNotNil(first)
        try await navigator.send(.select)
        let opening = try await advance { $0.isInOpening }
        XCTAssertNotNil(opening)
        XCTAssertFalse(navigator.options.canResume)
        let skipped = try await navigator.skipOpening()
        XCTAssertTrue(skipped)
        let packs = try await advance { $0.hasButtons }
        XCTAssertEqual(packs, 0)
        XCTAssertEqual(navigator.menuState?.highlights.buttons.count, 10)
        XCTAssertFalse(navigator.options.canResume)
    }
}
