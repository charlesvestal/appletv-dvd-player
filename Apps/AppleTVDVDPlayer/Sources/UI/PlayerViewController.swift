import UIKit
import DVDPlaybackCore

final class PlayerViewController: UIViewController {
    private let source: DVDSource

    init(source: DVDSource) {
        self.source = source
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses {
            switch press.type {
            case .upArrow:    handleCommand(.up)
            case .downArrow:  handleCommand(.down)
            case .leftArrow:  handleCommand(.left)
            case .rightArrow: handleCommand(.right)
            case .select:     handleCommand(.select)
            case .menu:       handleCommand(.menu)
            default: super.pressesBegan(presses, with: event)
            }
        }
    }

    private func handleCommand(_ cmd: DVDRemoteCommand) {
        // TODO: Forward to PlaybackSession
    }
}
