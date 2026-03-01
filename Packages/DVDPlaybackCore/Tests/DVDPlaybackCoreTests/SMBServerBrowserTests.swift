import XCTest
@testable import DVDPlaybackCore

final class SMBServerBrowserTests: XCTestCase {
    @MainActor
    func testCollectsDiscoveredServers() {
        let mock = MockBrowserTransport()
        let browser = SMBServerBrowser(transport: mock)
        browser.startBrowsing()

        mock.simulateServerFound(name: "MyNAS", host: "mynas.local")
        mock.simulateServerFound(name: "MediaPC", host: "mediapc.local")

        XCTAssertEqual(browser.discoveredServers.count, 2)
        XCTAssertEqual(browser.discoveredServers[0].name, "MyNAS")
        XCTAssertEqual(browser.discoveredServers[1].name, "MediaPC")
    }

    @MainActor
    func testRemovesLostServer() {
        let mock = MockBrowserTransport()
        let browser = SMBServerBrowser(transport: mock)
        browser.startBrowsing()

        mock.simulateServerFound(name: "MyNAS", host: "mynas.local")
        mock.simulateServerLost(name: "MyNAS")

        XCTAssertTrue(browser.discoveredServers.isEmpty)
    }
}

final class MockBrowserTransport: BrowserTransport {
    var onServerFound: ((SMBServer) -> Void)?
    var onServerLost: ((String) -> Void)?
    func start() {}
    func stop() {}

    func simulateServerFound(name: String, host: String) {
        onServerFound?(SMBServer(id: name, name: name, host: host))
    }

    func simulateServerLost(name: String) {
        onServerLost?(name)
    }
}
