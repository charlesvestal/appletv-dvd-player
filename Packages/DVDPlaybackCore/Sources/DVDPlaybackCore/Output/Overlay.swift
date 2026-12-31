import CoreGraphics
import DVDKit
import Foundation

/// Decides what to draw over the picture at a given time: subtitles, and the highlighted
/// button of a menu.
public final class Overlay: @unchecked Sendable {
    public enum Change: Sendable {
        case subpicture(Subpicture?, palette: [UInt32])
        case highlights(ButtonHighlights?)
        case menu(Bool)
    }

    private let lock = NSLock()
    private var pending: [(time: Int64, change: Change)] = []
    private var subpicture: Subpicture?
    private var palette: [UInt32] = []
    private var highlights: ButtonHighlights?
    private var isMenu = false
    private var videoSize = (width: 0, height: 0)
    private var aspect: CGFloat = 4 / 3
    private var drawnButton: Int?
    private var needsDrawing = true

    func setVideo(width: Int, height: Int, pixelAspect: VideoFrame.PixelAspect) {
        lock.withLock {
            if videoSize != (width, height) { needsDrawing = true }
            videoSize = (width, height)
            aspect = CGFloat(width * pixelAspect.width) / CGFloat(max(1, height * pixelAspect.height))
        }
    }

    /// Shape of the whole picture on screen.
    var aspectRatio: CGFloat { lock.withLock { aspect } }

    /// Whether a menu is on screen.
    var showsMenu: Bool { lock.withLock { isMenu } }

    /// Top and bottom of the visible part of the subtitles, from 0 to 1 of the picture height.
    var subtitleRows: ClosedRange<CGFloat>? {
        lock.withLock {
            guard let subpicture, subpicture.width > 0, videoSize.height > 0 else { return nil }
            // Text is often smaller than its subpicture. Look for pixels that are not transparent.
            func isVisible(_ index: Int) -> Bool { subpicture.colors >> (UInt32(subpicture.pixels[index] & 3) * 4) & 0xF != 0 }
            guard let first = subpicture.pixels.indices.first(where: isVisible),
                  let last = subpicture.pixels.indices.last(where: isVisible) else { return nil }
            let height = CGFloat(videoSize.height)
            return CGFloat(subpicture.y + first / subpicture.width) / height
                ... CGFloat(subpicture.y + last / subpicture.width + 1) / height
        }
    }

    func add(_ change: Change, at time: Int64) {
        lock.withLock {
            let index = pending.lastIndex { $0.time <= time }.map { $0 + 1 } ?? 0
            pending.insert((time, change), at: index)
        }
    }

    func clear() {
        lock.withLock {
            pending = []
            subpicture = nil
            highlights = nil
            needsDrawing = true
        }
    }

    enum Update {
        case unchanged
        case image(CGImage?)
    }

    /// Apply the changes up to a time. Returns a new image only if something changed.
    /// The button is a number from 1, or 0 for none.
    func update(at time: Int64, selectedButton: Int) -> Update {
        lock.withLock {
            while let first = pending.first, first.time <= time {
                pending.removeFirst()
                switch first.change {
                case .subpicture(let new, let colors):
                    if new != subpicture || colors != palette { needsDrawing = true }
                    subpicture = new
                    palette = colors
                case .highlights(let new):
                    if new?.buttons != highlights?.buttons || new?.colors != highlights?.colors { needsDrawing = true }
                    highlights = new
                case .menu(let new):
                    if new != isMenu { needsDrawing = true }
                    isMenu = new
                }
            }
            guard needsDrawing || drawnButton != selectedButton else { return .unchanged }
            needsDrawing = false
            drawnButton = selectedButton
            return .image(draw(selectedButton: selectedButton))
        }
    }

    private func draw(selectedButton: Int) -> CGImage? {
        guard let subpicture, videoSize.width > 0 else { return nil }
        var button: DVDButton?, colors: UInt32?
        if let highlights, highlights.buttons.indices.contains(selectedButton - 1) {
            button = highlights.buttons[selectedButton - 1]
            if let group = button?.colorGroup, highlights.colors.indices.contains(group) {
                colors = highlights.colors[group].selected
            }
        }
        let (width, height) = videoSize
        let pixels = SubpictureRenderer.render(subpicture, palette: palette, button: button, colors: colors,
                                               width: width, height: height)
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
