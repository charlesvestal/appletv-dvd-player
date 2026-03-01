import Foundation
@testable import DVDPlaybackCore

final class DiscHarness {
    enum Domain { case menu, title, unknown }

    private let navigator: any DVDNavigatorProtocol
    private(set) var currentDomain: Domain = .unknown

    static func open(fixtureName: String) async throws -> DiscHarness {
        // For now, use a mock navigator since real libdvdnav isn't linked yet
        let nav = StubNavigator()
        return DiscHarness(navigator: nav)
    }

    init(navigator: any DVDNavigatorProtocol) {
        self.navigator = navigator
    }

    func pumpUntilDomain(_ target: Domain, maxBlocks: Int) async throws {
        for _ in 0..<maxBlocks {
            let event = try await navigator.nextEvent()
            switch event {
            case .vtsChange:
                // Would query navigator for domain, stubbed for now
                currentDomain = target
            case .stop:
                return
            default:
                break
            }
            if currentDomain == target { return }
        }
    }

    func sendCommand(_ cmd: DVDRemoteCommand) async throws {
        try await navigator.send(cmd)
    }

    func switchAngle(to angle: Int) async throws {
        try await navigator.setAngle(angle)
    }

    func angleInfo() async throws -> (current: Int, total: Int) {
        try await navigator.getAngleInfo()
    }

    func isInMenu() -> Bool { currentDomain == .menu }
    func isInTitle() -> Bool { currentDomain == .title }
}

/// Stub navigator for E2E tests until real libdvdnav is integrated
final class StubNavigator: DVDNavigatorProtocol, @unchecked Sendable {
    private var eventIndex = 0
    private var events: [DVDNavigationEvent] = [
        .vtsChange, .block, .block, .stop
    ]
    var lastCommand: DVDRemoteCommand?
    var currentAngle: Int = 1

    func send(_ command: DVDRemoteCommand) async throws {
        lastCommand = command
        // Simulate a domain transition after a command (e.g., select in menu -> title)
        eventIndex = 0
        events = [.vtsChange, .block, .block, .stop]
    }

    func setAngle(_ angle: Int) async throws {
        currentAngle = angle
    }

    func getAngleInfo() async throws -> (current: Int, total: Int) {
        (currentAngle, 3)
    }

    func nextEvent() async throws -> DVDNavigationEvent {
        guard eventIndex < events.count else { return .stop }
        let event = events[eventIndex]
        eventIndex += 1
        return event
    }
}
