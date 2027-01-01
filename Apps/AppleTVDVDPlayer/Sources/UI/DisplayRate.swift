import AVFoundation
import AVKit
import UIKit
import os

private let log = Logger(subsystem: "com.dvdplayer", category: "Display")

/// Switches the TV to the rate of the disc, so that every picture stays up equally long.
/// tvOS does this only if Match Frame Rate is on in its settings.
@MainActor
enum DisplayRate {
    private static var manager: AVDisplayManager? {
        // AVKit adds the property to UIWindow, but it is loaded only if the app uses a class of it.
        guard NSStringFromClass(AVDisplayManager.self).isEmpty == false else { return nil }
        let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.keyWindow
        guard let window, window.responds(to: #selector(getter: UIWindow.avDisplayManager)) else { return nil }
        return window.avDisplayManager
    }

    /// Ask for a rate and wait until the TV has switched.
    static func match(_ rate: Double) async {
        guard let manager else {
            log.error("No display manager")
            return
        }
        guard manager.isDisplayCriteriaMatchingEnabled else {
            log.info("Match Frame Rate is off")
            return
        }
        let colors: [CFString: Any] = [
            kCMFormatDescriptionExtension_ColorPrimaries: kCMFormatDescriptionColorPrimaries_ITU_R_709_2,
            kCMFormatDescriptionExtension_TransferFunction: kCMFormatDescriptionTransferFunction_ITU_R_709_2,
            kCMFormatDescriptionExtension_YCbCrMatrix: kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2,
        ]
        var format: CMFormatDescription?
        CMVideoFormatDescriptionCreate(
            allocator: nil, codecType: kCMVideoCodecType_MPEG2Video, width: 720, height: rate == 50 ? 576 : 480,
            extensions: colors as CFDictionary, formatDescriptionOut: &format)
        guard let format else { return }
        manager.preferredDisplayCriteria = AVDisplayCriteria(refreshRate: Float(rate), formatDescription: format)
        // The switch starts a moment later, if one is needed. It can take a few seconds.
        try? await Task.sleep(for: .milliseconds(300))
        for _ in 0..<100 where manager.isDisplayModeSwitchInProgress { try? await Task.sleep(for: .milliseconds(50)) }
        log.info("Asked for \(rate) Hz. The screen runs at \(UIScreen.main.maximumFramesPerSecond) Hz")
    }

    /// Return to the normal rate.
    static func reset() { manager?.preferredDisplayCriteria = nil }
}
