import AVFoundation
import QuartzCore

/// The picture with subtitles and menu highlights on top.
/// Use it on the main thread, and call `update` for every screen refresh.
public final class PlayerLayer: CALayer, @unchecked Sendable {
    private let output: SampleBufferOutput
    private let overlayLayer = CALayer()

    public init(output: SampleBufferOutput) {
        self.output = output
        super.init()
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
        output.layer.frame = bounds
        overlayLayer.frame = AVMakeRect(
            aspectRatio: CGSize(width: output.overlay.aspectRatio, height: 1), insideRect: bounds)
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
