import XCTest
@testable import DVDPlaybackCore

final class DVDNavigatorTests: XCTestCase {
    func testTranslatesBlockOKEvent() {
        let event = DVDNavigationEvent.from(rawEvent: 0, length: 2048)
        XCTAssertEqual(event, .block)
    }

    func testTranslatesStopEvent() {
        let event = DVDNavigationEvent.from(rawEvent: 8, length: 0)
        XCTAssertEqual(event, .stop)
    }

    func testTranslatesStillFrameEvent() {
        let event = DVDNavigationEvent.from(rawEvent: 2, length: 255)
        XCTAssertEqual(event, .stillFrame(seconds: 255))
    }

    func testTranslatesHopChannel() {
        let event = DVDNavigationEvent.from(rawEvent: 12, length: 0)
        XCTAssertEqual(event, .hopChannel)
    }

    func testRemoteCommandMapping() {
        XCTAssertEqual(DVDRemoteCommand.up.dvdnavAction, "upper_button_select")
        XCTAssertEqual(DVDRemoteCommand.down.dvdnavAction, "lower_button_select")
        XCTAssertEqual(DVDRemoteCommand.left.dvdnavAction, "left_button_select")
        XCTAssertEqual(DVDRemoteCommand.right.dvdnavAction, "right_button_select")
        XCTAssertEqual(DVDRemoteCommand.select.dvdnavAction, "button_activate")
        XCTAssertEqual(DVDRemoteCommand.menu.dvdnavAction, "menu_call")
    }

    func testUnknownRawEventMapsToNop() {
        let event = DVDNavigationEvent.from(rawEvent: 99, length: 0)
        XCTAssertEqual(event, .nop)
    }
}
