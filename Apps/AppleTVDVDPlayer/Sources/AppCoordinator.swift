import UIKit
import DVDPlaybackCore

final class AppCoordinator {
    private let navigationController: UINavigationController
    private(set) var didPresentPlayer = false

    init(navigationController: UINavigationController) {
        self.navigationController = navigationController
    }

    func start() {
        let picker = SourcePickerViewController()
        picker.onSourceSelected = { [weak self] source in
            self?.didSelectSource(source)
        }
        navigationController.viewControllers = [picker]
    }

    func didSelectSource(_ source: DVDSource) {
        let player = PlayerViewController(source: source)
        navigationController.pushViewController(player, animated: true)
        didPresentPlayer = true
    }
}
