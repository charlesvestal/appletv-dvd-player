import DVDKit
import DVDNetwork
import DVDPlaybackCore
import SwiftUI
import UIKit
import os

private let log = Logger(subsystem: "com.dvdplayer", category: "Player")

/// Plays a disc.
///
/// On a menu, the arrows and select go to the disc. Before its buttons appear, right skips to
/// them and select opens the options. During a film, left and right skip 10
/// seconds, or a chapter if they are held, and select opens the options. While the film is
/// paused, left, right and swipes choose another time, and Play goes there. Holding select
/// opens the options everywhere. Back goes up one level: from the film to its menu, up through the menus, then out of the player.
/// Holding Play/Pause offers to return to the list. tvOS keeps holding Back for itself.
final class PlayerViewController: UIViewController {
    private let disc: Disc
    private let share: any SMBFiles
    private let library: Library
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

    private let transport = Transport()
    private var hidesTransportAt = Date.distantPast
    /// The latest place in a film, to continue there after an error or another day.
    private var lastPlace: PlaybackSession.Place?
    private var startsAt: DVDBookmark?
    private var savedAt = Date()
    private var waitingSince: Date?
    /// Set while another app or the system has the screen.
    private var left: (wasPaused: Bool, lostPicture: Bool)?
    /// Playback failed while the app was in the background.
    private var failedInBackground = false
    /// -1 or 1 while left or right is down.
    private var arrow = 0.0
    private var arrowWasHeld = false
    private var scanCount = 0
    private var panStart: Double?

    /// Show the player over everything else.
    /// - Parameter asks: Whether to ask before continuing at the saved place.
    static func present(_ disc: Disc, share: any SMBFiles, library: Library, asks: Bool = true) {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        guard var top = scene?.keyWindow?.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        guard !(top is PlayerViewController), !(top is UIAlertController) else { return }
        let start = { (place: SavedPlace?) in
            let player = PlayerViewController(disc: disc, share: share, library: library, startsAt: place?.bookmark)
            player.modalPresentationStyle = .fullScreen
            top.present(player, animated: true)
        }
        guard let place = library.savedPlace(for: disc.location) else { return start(nil) }
        guard asks else { return start(place) }
        let alert = UIAlertController(title: disc.title, message: "You stopped at \(place.progress).", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Continue", style: .default) { _ in start(place) })
        alert.addAction(UIAlertAction(title: "Start from the Beginning", style: .default) { _ in start(nil) })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        top.present(alert, animated: true)
    }

    private init(disc: Disc, share: any SMBFiles, library: Library, startsAt: DVDBookmark?) {
        self.disc = disc
        self.share = share
        self.library = library
        self.startsAt = startsAt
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

        transport.title = disc.title
        let bar = UIHostingController(rootView: TransportBar(transport: transport))
        bar.view.backgroundColor = .clear
        bar.view.isUserInteractionEnabled = false
        bar.view.frame = view.bounds
        bar.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addChild(bar)
        view.addSubview(bar.view)
        bar.didMove(toParent: self)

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
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
        pan.delegate = self
        view.addGestureRecognizer(pan)
        // tvOS closes the player on Back unless a gesture takes the press.
        let back = UITapGestureRecognizer(target: self, action: #selector(back))
        back.allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
        view.addGestureRecognizer(back)
        NotificationCenter.default.addObserver(
            self, selector: #selector(appLeaves), name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(appLosesPicture), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(appReturns), name: UIApplication.didBecomeActiveNotification, object: nil)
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
        savePlace()
        displayLink?.invalidate()
        displayLink = nil
        playback?.cancel()
        session?.stop()
        DisplayRate.reset()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    @objc private func refresh() {
        let mode = PictureMode.saved
        if playerLayer.pictureMode != mode { playerLayer.pictureMode = mode }
        playerLayer.update(selectedButton: session?.selectedButton ?? 0)
        updateSpinner()
        updateTransport()
        let isPlaying = session != nil && session?.isPaused == false
        // The screen saver may start while a disc is paused.
        if UIApplication.shared.isIdleTimerDisabled != isPlaying { UIApplication.shared.isIdleTimerDisabled = isPlaying }
    }

    /// Show the spinner if nothing arrives for a while.
    private func updateSpinner() {
        guard session?.isWaiting ?? (playback != nil) else {
            waitingSince = nil
            if spinner.isAnimating { spinner.stopAnimating() }
            return
        }
        let since = waitingSince ?? Date()
        waitingSince = since
        if Date().timeIntervalSince(since) > 0.8, !spinner.isAnimating { spinner.startAnimating() }
    }

    private func updateTransport() {
        guard let session else { return }
        if let place = session.place {
            lastPlace = place
            transport.elapsed = place.elapsed
            transport.duration = place.duration
            if Date().timeIntervalSince(savedAt) > 15 { savePlace() }
        } else if navigator?.isInMenu == true {
            hideTransport()
        }
        let isPaused = session.isPaused
        if transport.isPaused != isPaused { transport.isPaused = isPaused }
        let isVisible = presentedViewController == nil && transport.duration > 0
            && (Date() < hidesTransportAt || isPaused && session.place != nil)
        if transport.isVisible != isVisible { transport.isVisible = isVisible }
    }

    private func showTransport() {
        transport.chapterStarts = navigator?.chapterStarts ?? []
        hidesTransportAt = Date() + 3
    }

    private func hideTransport() {
        hidesTransportAt = .distantPast
        transport.target = nil
    }

    private func savePlace() {
        savedAt = Date()
        // In a menu, this is the place where the film stopped.
        if let lastPlace { library.savePlace(lastPlace, of: disc) }
    }

    // MARK: - Playback

    private func play() {
        let disc = disc, share = share, output = output, start = startsAt
        let language = Locale.preferredLanguages.first.map { String($0.prefix(2)) } ?? "en"
        playback = Task { [weak self] in
            do {
                let provider = try await share.openDisc(disc.location.path)
                let navigator = try await NativeDVDNavigator(provider: provider, language: language)
                if let start, !navigator.open(start) { log.error("The saved place does not fit this disc") }
                await DisplayRate.match(navigator.refreshRate)
                let channels = try SampleBufferOutput.prepareAudio()
                log.info("Audio output has \(channels) channels")
                let session = PlaybackSession(
                    navigator: navigator, decoder: try LiveDVDDecoder(maxAudioChannels: channels), output: output)
                guard let self, !Task.isCancelled else { return }
                self.navigator = navigator
                self.session = session
                #if DEBUG
                self.reportPictures()
                #endif
                try await Task.detached(priority: .userInitiated) { try await session.start() }.value
                guard !Task.isCancelled else { return }
                self.close()
            } catch is CancellationError {
            } catch {
                log.error("Playback failed: \(error)")
                self?.show(error)
            }
        }
    }

    #if DEBUG
    /// Save counts of dropped pictures to Library/Caches/pictures.txt, to read with
    /// `devicectl device copy from --domain-type appDataContainer`.
    private func reportPictures() {
        Task { [weak self] in
            var last = (total: 0, dropped: 0), lines: [String] = []
            let file = URL.cachesDirectory.appending(path: "pictures.txt")
            while let self, playback?.isCancelled == false {
                if let counts = await output.pictureCounts() {
                    let now = Date().formatted(date: .omitted, time: .standard)
                    lines.append("\(now) film \(Int(session?.place?.elapsed ?? -1)) s, +\(counts.total - last.total) pictures, "
                        + "+\(counts.dropped - last.dropped) dropped, screen \(UIScreen.main.maximumFramesPerSecond) Hz, "
                        + "waiting \(session?.isWaiting == true)")
                    try? lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
                    last = counts
                }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }
    #endif

    private func show(_ error: any Error) {
        guard viewIfLoaded?.window != nil else { return }
        playback = nil
        session = nil
        savePlace()
        spinner.stopAnimating()
        hideTransport()
        transport.isVisible = false
        if left?.lostPicture == true {
            failedInBackground = true
            return
        }
        let message: String
        switch error {
        case ISOImageError.noDVD, DVDDiscLoaderError.vmgNotFound: message = "There is no DVD here."
        case is DVDDiscLoaderError: message = "The disc information is damaged."
        case VOBReaderError.sectorNotAvailable: message = "Part of the disc is missing."
        default: message = error.explanation
        }
        let alert = UIAlertController(title: "Cannot Play “\(disc.title)”", message: message, preferredStyle: .alert)
        let retry = UIAlertAction(title: "Try Again", style: .default) { [weak self] _ in
            self?.restart()
        }
        alert.addAction(retry)
        alert.preferredAction = retry
        alert.addAction(UIAlertAction(title: "Close", style: .cancel) { [weak self] _ in self?.close() })
        if presentedViewController != nil {
            dismiss(animated: false) { self.present(alert, animated: true) }
        } else {
            present(alert, animated: true)
        }
    }

    private func close() {
        // From the presenter, so that open options close too.
        presentingViewController?.dismiss(animated: true)
    }

    // MARK: - Leaving the app

    @objc private func appLeaves() {
        left = (session?.isPaused ?? false, false)
        session?.setPaused(true)
        savePlace()
    }

    @objc private func appLosesPicture() { left?.lostPicture = true }

    /// The system drops the picture and the connection while the app is in the background.
    @objc private func appReturns() {
        guard let (wasPaused, lostPicture) = left else { return }
        left = nil
        // A film waits for the viewer. A menu goes on, because nothing shows that it is paused.
        let isPaused = wasPaused || session?.place != nil
        guard lostPicture else {
            session?.setPaused(isPaused)
            return
        }
        Task {
            await (share as? SMBShare)?.reconnect()
            if failedInBackground {
                failedInBackground = false
                return restart()
            }
            guard let session else { return }
            _ = try? SampleBufferOutput.prepareAudio()
            session.redraw(paused: isPaused)
        }
    }

    private func restart() {
        startsAt = lastPlace?.bookmark ?? startsAt
        output.flush(at: 0)
        spinner.startAnimating()
        play()
    }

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
            case .leftArrow: arrowBegan(.left)
            case .rightArrow: arrowBegan(.right)
            case .pageUp: skipChapter(1)
            case .pageDown: skipChapter(-1)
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
            case .leftArrow, .rightArrow: arrowEnded()
            case .upArrow, .downArrow, .pageUp, .pageDown: break
            default: super.pressesEnded([press], with: event)
            }
        }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        cancelHold()
        arrow = 0
        super.pressesCancelled(presses, with: event)
    }

    private func cancelHold() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(selectHeld), object: nil)
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(playPauseHeld), object: nil)
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(arrowHeld), object: nil)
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
        } else if !options.isInMenu || options.isInOpening {
            showOptions()
        }
    }

    private func skipOpening() {
        guard let session else { return }
        Task { _ = try? await session.skipOpening() }
    }

    // MARK: - Moving in the film

    private func arrowBegan(_ command: DVDRemoteCommand) {
        guard let options = navigator?.options else { return }
        if options.hasButtons { return send(command) }
        if options.isInOpening, command == .right { return skipOpening() }
        guard !options.isInMenu else { return }
        arrow = command == .left ? -1 : 1
        arrowWasHeld = false
        scanCount = 0
        perform(#selector(arrowHeld), with: nil, afterDelay: 0.5)
    }

    private func arrowEnded() {
        cancelHold()
        if arrow != 0, !arrowWasHeld { skip(arrow * 10) }
        arrow = 0
    }

    @objc private func arrowHeld() {
        guard arrow != 0 else { return }
        arrowWasHeld = true
        guard session?.isPaused == true else { return skipChapter(Int(arrow)) }
        // Faster the longer it is held.
        scanCount += 1
        skip(arrow * (scanCount < 10 ? 10 : scanCount < 25 ? 30 : 60))
        perform(#selector(arrowHeld), with: nil, afterDelay: 0.12)
    }

    /// Move the target. During playback, go there after the last press.
    private func skip(_ seconds: Double) {
        guard let session, session.place != nil || transport.target != nil, transport.duration > 0 else { return }
        setTarget((transport.target ?? transport.elapsed) + seconds)
        guard !session.isPaused else { return }
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(goToTarget), object: nil)
        perform(#selector(goToTarget), with: nil, afterDelay: 0.35)
    }

    private func setTarget(_ time: Double) {
        transport.target = min(max(0, transport.duration - 3), max(0, time))
        showTransport()
    }

    @objc private func goToTarget() {
        guard let session, let target = transport.target else { return }
        showTransport()
        Task {
            let went = (try? await session.seek(to: target)) == true
            // Keep the target on the bar until the picture is there.
            for _ in 0..<50 where went && session.place == nil { try? await Task.sleep(for: .milliseconds(50)) }
            updateTransport()
            // The viewer may have pressed again.
            if transport.target == target { transport.target = nil }
            if !went { status.show("Cannot go there") }
        }
    }

    private func skipChapter(_ step: Int) {
        guard let session, let navigator else { return }
        let options = navigator.options
        if options.isInOpening, step > 0 { return skipOpening() }
        guard session.place != nil else { return }
        guard options.chapterCount > 1 else { return status.show("No chapters") }
        // Like a CD player: first go to the start of this chapter.
        let starts = navigator.chapterStarts
        let start = starts.last { $0 <= transport.elapsed + 0.5 } ?? 0
        let restarts = step < 0 && transport.elapsed - start > 5
        let chapter = max(1, options.chapter + (restarts ? 0 : step))
        guard chapter <= options.chapterCount else { return status.show("Last chapter") }
        transport.target = nil
        session.playChapter(chapter)
        showTransport()
    }

    /// Swipes choose a time while the film is paused.
    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            panStart = transport.shown
        case .changed:
            guard let start = panStart, session?.isPaused == true else { return }
            // One swipe across the remote covers a tenth of the film.
            let range = max(60, transport.duration / 10)
            setTarget(start + pan.translation(in: view).x / view.bounds.width * range)
        default:
            panStart = nil
        }
    }

    private func select() {
        if session?.isPaused == true, transport.target != nil { return goToTarget() }
        guard let options = navigator?.options else { return }
        if options.hasButtons { send(.select) } else if !options.isInMenu || options.isInOpening { showOptions() }
    }

    private func playPause() {
        guard let session, let options = navigator?.options else { return }
        if options.canResume, options.hasButtons { return send(.resume) }
        if session.isPaused, transport.target != nil { return goToTarget() }
        session.setPaused(!session.isPaused)
        if session.place != nil {
            showTransport()
        } else {
            status.show(session.isPaused ? "Paused" : "Playing", stays: session.isPaused)
        }
    }

    @objc private func back() {
        // First give up choosing a time.
        if session?.isPaused == true, transport.target != nil {
            transport.target = nil
            return
        }
        hideTransport()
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
            if action == .skipOpening { return self.skipOpening() }
            if action == .discMenu, !session.openDiscMenu() { self.status.show("This disc has no menu") }
        }
        let options = UIHostingController(rootView: view)
        options.view.backgroundColor = .clear
        options.modalPresentationStyle = .overFullScreen
        options.modalTransitionStyle = .crossDissolve
        present(options, animated: true)
    }
}

extension PlayerViewController: UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard let pan = gesture as? UIPanGestureRecognizer else { return true }
        let movement = pan.translation(in: view)
        return session?.isPaused == true && session?.place != nil && abs(movement.x) > abs(movement.y)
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
