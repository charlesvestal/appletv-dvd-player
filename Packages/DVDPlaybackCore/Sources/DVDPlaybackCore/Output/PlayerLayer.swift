import AVFoundation
import QuartzCore

/// The picture with subtitles and menu highlights on top.
/// Use it on the main thread, and call `update` for every screen refresh.
public final class PlayerLayer: CALayer, @unchecked Sendable {
    private let output: SampleBufferOutput
    private let overlayLayer = CALayer()
    /// Menus always show the whole picture, so that no button is cut off.
    public var pictureMode = PictureMode.original {
        didSet { place() }
    }

    public init(output: SampleBufferOutput) {
        self.output = output
        super.init()
        masksToBounds = true
        addSublayer(output.layer)
        addSublayer(overlayLayer)
    }

    /// Core Animation copies layers with this for animations.
    public override init(layer: Any) {
        output = (layer as! PlayerLayer).output
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) { fatalError() }

    public override func layoutSublayers() {
        super.layoutSublayers()
        place()
    }

    private func place() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let mode = output.overlay.showsMenu ? .original : pictureMode
        let gravity: AVLayerVideoGravity = switch mode {
        case .original: .resizeAspect
        case .zoom: .resizeAspectFill
        case .stretch: .resize
        }
        let video = output.layer
        MainActor.assumeIsolated { video.videoGravity = gravity }
        output.layer.frame = bounds
        var frame = mode.frame(aspectRatio: output.overlay.aspectRatio, in: bounds)
        if mode == .zoom, let rows = output.overlay.subtitleRows {
            frame.origin.y += PictureMode.subtitleShift(rows: rows, picture: frame, in: bounds)
        }
        overlayLayer.frame = frame
        CATransaction.commit()
    }

    /// - Parameter selectedButton: Highlighted menu button from 1, or 0.
    public func update(selectedButton: Int) {
        guard case .image(let image) = output.overlay.update(at: output.time, selectedButton: selectedButton) else { return }
        place()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        overlayLayer.contents = image
        CATransaction.commit()
    }
}
