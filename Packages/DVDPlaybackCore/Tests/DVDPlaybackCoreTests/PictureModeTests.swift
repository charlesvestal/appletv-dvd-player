import DVDKit
import XCTest
@testable import DVDPlaybackCore

final class PictureModeTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)

    func testFrames() {
        func check(_ mode: PictureMode, _ aspect: CGFloat, _ expected: CGRect, line: UInt = #line) {
            let frame = mode.frame(aspectRatio: aspect, in: screen)
            for (value, wanted) in [(frame.minX, expected.minX), (frame.minY, expected.minY),
                                    (frame.width, expected.width), (frame.height, expected.height)] {
                XCTAssertEqual(value, wanted, accuracy: 0.01, line: line)
            }
        }
        check(.original, 4 / 3, CGRect(x: 240, y: 0, width: 1440, height: 1080))
        check(.zoom, 4 / 3, CGRect(x: 0, y: -180, width: 1920, height: 1440))
        check(.stretch, 4 / 3, screen)
        for mode in PictureMode.allCases { check(mode, 16 / 9, screen) }
    }

    /// Zoom must not cut off subtitles.
    func testSubtitlesStayVisible() throws {
        let overlay = Overlay()
        overlay.setVideo(width: 720, height: 480, pixelAspect: .init(width: 8, height: 9))
        // Text in rows 440 to 449 of a subpicture with transparent rows around it.
        var subpicture = Subpicture()
        subpicture.y = 400
        subpicture.width = 720
        subpicture.height = 80
        subpicture.pixels = (0..<720 * 80).map { (40..<50).contains($0 / 720) ? 1 : 0 }
        subpicture.colors = 0x00F0
        overlay.add(.subpicture(subpicture, palette: [UInt32](repeating: 0, count: 16)), at: 0)
        _ = overlay.update(at: 0, selectedButton: 0)
        let rows = try XCTUnwrap(overlay.subtitleRows)
        XCTAssertEqual(rows.lowerBound, 440 / 480, accuracy: 0.0001)
        XCTAssertEqual(rows.upperBound, 450 / 480, accuracy: 0.0001)

        let picture = PictureMode.zoom.frame(aspectRatio: overlay.aspectRatio, in: screen)
        let shift = PictureMode.subtitleShift(rows: rows, picture: picture, in: screen)
        XCTAssertEqual(picture.minY + rows.upperBound * picture.height + shift, 1026, accuracy: 0.01)
        XCTAssertEqual(PictureMode.subtitleShift(rows: 0.4...0.5, picture: picture, in: screen), 0)
    }
}
