import XCTest
@testable import DVDPlaybackCore

final class E2EDiscBehaviorTests: XCTestCase {
    func testOpenAndReachMenuDomain() async throws {
        let harness = try await DiscHarness.open(fixtureName: "sample_menu")
        try await harness.pumpUntilDomain(.menu, maxBlocks: 500)
        XCTAssertTrue(harness.isInMenu())
    }

    func testNavigateMenuAndStartTitle() async throws {
        let harness = try await DiscHarness.open(fixtureName: "sample_menu")
        try await harness.pumpUntilDomain(.menu, maxBlocks: 500)
        try await harness.sendCommand(.select)
        // After select in menu, would transition to title
        try await harness.pumpUntilDomain(.title, maxBlocks: 100)
        XCTAssertTrue(harness.isInTitle())
    }

    func testAngleSwitchDuringPlayback() async throws {
        let harness = try await DiscHarness.open(fixtureName: "sample_angles")
        try await harness.pumpUntilDomain(.title, maxBlocks: 500)
        try await harness.switchAngle(to: 2)
        let info = try await harness.angleInfo()
        XCTAssertEqual(info.current, 2)
    }
}
