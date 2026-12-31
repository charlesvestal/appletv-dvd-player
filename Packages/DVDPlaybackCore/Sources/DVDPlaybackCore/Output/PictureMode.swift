import CoreGraphics

/// How the picture fits the screen.
public enum PictureMode: String, CaseIterable, Sendable {
    /// Show the whole picture in its own shape.
    case original
    /// Fill the screen in the right shape, and cut off what does not fit.
    case zoom
    /// Fill the screen with the whole picture, in the wrong shape.
    case stretch

    /// Where to draw a picture with this aspect ratio.
    func frame(aspectRatio: CGFloat, in bounds: CGRect) -> CGRect {
        guard self != .stretch, aspectRatio > 0, bounds.height > 0 else { return bounds }
        let isWider = aspectRatio > bounds.width / bounds.height
        let size = isWider == (self == .original)
            ? CGSize(width: bounds.width, height: bounds.width / aspectRatio)
            : CGSize(width: bounds.height * aspectRatio, height: bounds.height)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    /// How far to move subtitles so that zoom does not cut them off.
    /// - Parameter rows: Top and bottom of the text, from 0 to 1 of the picture height.
    static func subtitleShift(rows: ClosedRange<CGFloat>, picture: CGRect, in bounds: CGRect) -> CGFloat {
        let margin = bounds.height * 0.05
        let top = picture.minY + rows.lowerBound * picture.height
        let bottom = picture.minY + rows.upperBound * picture.height
        if bottom > bounds.maxY - margin { return bounds.maxY - margin - bottom }
        if top < bounds.minY + margin { return bounds.minY + margin - top }
        return 0
    }
}
