import DVDKit
import DVDNetwork
import DVDPlaybackCore
import SwiftUI
import UIKit
import os

private let log = Logger(subsystem: "com.dvdplayer", category: "Player")

/// Plays a disc.
///
/// On a menu, the arrows and select go to the disc. During a film, left and right change the
/// chapter, and select opens the options. Holding select opens them everywhere. Back goes
/// up one level: from the film to its menu, up through the menus, then out of the player.
/// Holding Play/Pause offers to return to the list. tvOS keeps holding Back for itself.
final class PlayerViewController: UIViewController {
    private let disc: Disc
    private let share: any SMBFiles
    private var session: PlaybackSession?
    private var navigator: NativeDVDNavigator?
    private var playback: Task<Void, Never>?

    #if DEBUG
    /// Automatic tests run without sound.
    private let output = SampleBufferOutput(volume: ProcessInfo.processInfo.environment["MUTE"] == nil ? 1 : 0)
    #else
    private let output = SampleBufferOutput()
    #endif
    private lazy var playerLayer = PlayerLayer(output: output)
    private var displayLink: CADisplayLink?
    private let spinner = UIActivityIndicatorView(style: .large)
    private let status = StatusLabel()
    private var selectWasHeld = false
    private var playPauseWasHeld = false

    /// Show the player over everything else.
    static func present(_ disc: Disc, share: any SMBFiles) {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        guard var top = scene?.keyWindow?.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        guard !(top is PlayerViewController) else { return }
        let player = PlayerViewController(disc: disc, share: share)
        player.modalPresentationStyle = .fullScreen
        top.present(player, animated: true)
    }

    private init(disc: Disc, share: any SMBFiles) {
        self.disc = disc
        self.share = share
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - View

    /// Remote presses only arrive at a view that has focus.
    private final class FocusView: UIView {
        override var canBecomeFocused: Bool { true }
    }

    override func loadView() { view = FocusView() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.layer.addSublayer(playerLayer)
        view.accessibilityIdentifier = "player"

        for item in [spinner, status] as [UIView] {
            item.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(item)
        }
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            status.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            status.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
        ])
        spinner.startAnimating()

        for direction in [UISwipeGestureRecognizer.Direction.up, .down, .left, .right] {
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(swiped))
            swipe.direction = direction
            view.addGestureRecognizer(swipe)
        }
        // tvOS closes the player on Back unless a gesture takes the press.
        let back = UITapGestureRecognizer(target: self, action: #selector(back))
        back.allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
        view.addGestureRecognizer(back)
        NotificationCenter.default.addObserver(
            self, selector: #selector(pause), name: UIApplication.willResignActiveNotification, object: nil)
        play()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = view.bounds
        CATransaction.commit()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // The display link keeps its target, so it is stopped in viewDidDisappear.
        let link = CADisplayLink(target: self, selector: #selector(refresh))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        displayLink?.invalidate()
        displayLink = nil
        playback?.cancel()
        session?.stop()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    @objc private func refresh() {
        let mode = PictureMode.saved
        if playerLayer.pictureMode != mode { playerLayer.pictureMode = mode }
        playerLayer.update(selectedButton: session?.selectedButton ?? 0)
        if output.time > 0, spinner.isAnimating { spinner.stopAnimating() }
        let isPlaying = session != nil && session?.isPaused == false
        // The screen saver may start while a disc is paused.
        if UIApplication.shared.isIdleTimerDisabled != isPlaying { UIApplication.shared.isIdleTimerDisabled = isPlaying }
    }

    // MARK: - Playback

    private func play() {
        let disc = disc, share = share, output = output
        playback = Task { [weak self] in
            do {
                let provider = try await share.openDisc(disc.location.path)
                let navigator = try await NativeDVDNavigator(provider: provider)
                let channels = try SampleBufferOutput.prepareAudio()
                log.info("Audio output has \(channels) channels")
                let session = PlaybackSession(
                    navigator: navigator, decoder: try LiveDVDDecoder(maxAudioChannels: channels), output: output)
                guard let self, !Task.isCancelled else { return }
                self.navigator = navigator
                self.session = session
                try await Task.detached(priority: .userInitiated) { try await session.start() }.value
                self.close()
            } catch is CancellationError {
            } catch {
                log.error("Playback failed: \(error)")
                self?.show(error)
            }
        }
    }

    private func show(_ error: any Error) {
        guard viewIfLoaded?.window != nil else { return }
        spinner.stopAnimating()
        let message: String
        switch error {
        case ISOImageError.noDVD, DVDDiscLoaderError.vmgNotFound: message = "There is no DVD here."
        case is DVDDiscLoaderError: message = "The disc information is damaged."
        case VOBReaderError.sectorNotAvailable: message = "Part of the disc is missing."
        default: message = error.explanation
        }
        let alert = UIAlertController(title: "Cannot Play “\(disc.title)”", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak self] _ in self?.close() })
        (presentedViewController ?? self).present(alert, animated: true)
    }

    private func close() {
        // From the presenter, so that open options close too.
        presentingViewController?.dismiss(animated: true)
    }

    @objc private func pause() { session?.setPaused(true) }

    // MARK: - Remote

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses {
            // Presses that the options do not use come here too.
            guard presentedViewController == nil || press.type == .playPause else {
                super.pressesBegan([press], with: event)
                continue
            }
            switch press.type {
            case .upArrow: move(.up)
            case .downArrow: move(.down)
            case .leftArrow: move(.left)
            case .rightArrow: move(.right)
            case .playPause:
                playPauseWasHeld = false
                perform(#selector(playPauseHeld), with: nil, afterDelay: 0.6)
            case .select:
                selectWasHeld = false
                perform(#selector(selectHeld), with: nil, afterDelay: 0.6)
            default: super.pressesBegan([press], with: event)
            }
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses {
            guard presentedViewController == nil || press.type == .playPause else {
                super.pressesEnded([press], with: event)
                continue
            }
            switch press.type {
            case .select:
                cancelHold()
                if !selectWasHeld { select() }
            case .playPause:
                cancelHold()
                if !playPauseWasHeld { playPause() }
            case .upArrow, .downArrow, .leftArrow, .rightArrow: break
            default: super.pressesEnded([press], with: event)
            }
        }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        cancelHold()
        super.pressesCancelled(presses, with: event)
    }

    private func cancelHold() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(selectHeld), object: nil)
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(playPauseHeld), object: nil)
    }

    @objc private func selectHeld() {
        selectWasHeld = true
        showOptions()
    }

    @objc private func playPauseHeld() {
        playPauseWasHeld = true
        guard !(presentedViewController is UIAlertController) else { return }
        if presentedViewController != nil {
            dismiss(animated: true) { [weak self] in self?.askToLeave() }
        } else {
            askToLeave()
        }
    }

    private func askToLeave() {
        let wasPaused = session?.isPaused ?? true
        session?.setPaused(true)
        let alert = UIAlertController(title: "Return to the List?", message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Return to List", style: .default) { [weak self] _ in self?.close() })
        alert.addAction(UIAlertAction(title: "Keep Watching", style: .cancel) { [weak self] _ in
            if !wasPaused { self?.session?.setPaused(false) }
        })
        present(alert, animated: true)
    }

    /// Swipes move between buttons only. During a film they would be easy to make by accident.
    @objc private func swiped(_ swipe: UISwipeGestureRecognizer) {
        guard navigator?.options.hasButtons == true else { return }
        switch swipe.direction {
        case .up: move(.up)
        case .down: move(.down)
        case .left: move(.left)
        default: move(.right)
        }
    }

    private func move(_ command: DVDRemoteCommand) {
        guard let options = navigator?.options else { return }
        if options.hasButtons {
            send(command)
        } else if options.isInMenu {
            return
        } else if command == .left || command == .right {
            guard options.chapterCount > 1 else { return }
            let chapter = min(options.chapterCount, max(1, options.chapter + (command == .right ? 1 : -1)))
            // The last chapter has no next one, and going there again would start it over.
            guard command == .left || chapter != options.chapter else { return }
            send(command == .right ? .nextChapter : .previousChapter)
            status.show("Chapter \(chapter) of \(options.chapterCount)")
        } else {
            showOptions()
        }
    }

    private func select() {
        guard let options = navigator?.options else { return }
        if options.hasButtons { send(.select) } else if !options.isInMenu { showOptions() }
    }

    private func playPause() {
        guard let session, let options = navigator?.options else { return }
        if options.canResume { return send(.resume) }
        session.setPaused(!session.isPaused)
        status.show(session.isPaused ? "Paused" : "Playing", stays: session.isPaused)
    }

    @objc private func back() {
        if session?.goBack() != true { close() }
    }

    private func send(_ command: DVDRemoteCommand) {
        guard let session else { return }
        if session.isPaused { status.hide() }
        Task { try? await session.handleRemoteCommand(command) }
    }

    private func showOptions() {
        guard let session, let navigator, presentedViewController == nil else { return }
        let view = OptionsView(title: disc.title, navigator: navigator, session: session) { [weak self] action in
            guard let self else { return }
            if action == .close { return self.close() }
            self.dismiss(animated: true)
            if action == .discMenu, !session.openDiscMenu() { self.status.show("This disc has no menu") }
        }
        let options = UIHostingController(rootView: view)
        options.view.backgroundColor = .clear
        options.modalPresentationStyle = .overFullScreen
        options.modalTransitionStyle = .crossDissolve
        present(options, animated: true)
    }
}

/// Short messages in the corner.
private final class StatusLabel: UIView {
    private let label = UILabel()

    init() {
        super.init(frame: .zero)
        backgroundColor = UIColor(white: 0, alpha: 0.65)
        layer.cornerRadius = 16
        alpha = 0
        label.font = .preferredFont(forTextStyle: .headline)
        label.textColor = .white
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -28),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ text: String, stays: Bool = false) {
        label.text = text
        alpha = 1
        NSObject.cancelPreviousPerformRequests(withTarget: self)
        if !stays { perform(#selector(hide), with: nil, afterDelay: 2) }
    }

    @objc func hide() { UIView.animate(withDuration: 0.3) { self.alpha = 0 } }
}
