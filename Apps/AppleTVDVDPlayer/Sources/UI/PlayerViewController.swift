import UIKit
import os

private let log = Logger(subsystem: "com.dvdplayer", category: "PlayerVC")

final class PlayerViewController: UIViewController {
    private let source: DVDSource
    private var session: PlaybackSession?
    private var playbackTask: Task<Void, Never>?

    private let output = SampleBufferOutput()
    private lazy var playerLayer = PlayerLayer(output: output)
    private var displayLink: CADisplayLink?

    init(source: DVDSource) {
        self.source = source
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        view.layer.addSublayer(playerLayer)

        // Show loading indicator
        let spinner = UIActivityIndicatorView(style: .large)
        spinner.center = view.center
        spinner.tag = 999
        spinner.startAnimating()
        view.addSubview(spinner)

        startPlayback()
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
        let link = CADisplayLink(target: self, selector: #selector(updateOverlay))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc private func updateOverlay() {
        playerLayer.update(selectedButton: session?.selectedButton ?? 0)
    }

    private func startPlayback() {
        playbackTask = Task { [weak self] in
            guard let self else { return }
            do {
                log.info("Starting playback for \(self.source.path)")

                // Build the data source from SMB
                let dataSource = try await self.createDataSource()
                log.info("Data source created")

                // Create navigator and decoder
                let navigator: any DVDNavigatorProtocol
                let decoder: any DVDDecoderProtocol

                if source.kind == .videoTSDirectory {
                    log.info("Creating SMBDVDFileProvider for VIDEO_TS directory")
                    let fileProvider = SMBDVDFileProvider(
                        client: try await SMBClientFactory.createClient(
                            host: source.host, share: source.share,
                            username: source.user ?? "guest", password: source.password ?? ""),
                        basePath: source.path)
                    log.info("Creating NativeDVDNavigator...")
                    navigator = try await NativeDVDNavigator(provider: fileProvider)
                    log.info("NativeDVDNavigator created successfully")
                    #if HAS_DVD_BRIDGES
                    decoder = try LiveDVDDecoder()
                    log.info("Using LiveDVDDecoder (FFmpeg)")
                    #else
                    decoder = DVDDecoder()
                    log.info("Using stub DVDDecoder (no FFmpeg)")
                    #endif
                } else {
                    #if HAS_DVD_BRIDGES
                    navigator = try LiveDVDNavigator(dataSource: dataSource)
                    decoder = try LiveDVDDecoder()
                    #else
                    navigator = StubPlaybackNavigator()
                    decoder = DVDDecoder()
                    #endif
                }

                let session = PlaybackSession(navigator: navigator, decoder: decoder, output: output)
                session.delegate = self
                self.session = session

                await MainActor.run {
                    self.view.viewWithTag(999)?.removeFromSuperview()
                }

                log.info("Starting PlaybackSession...")
                try await session.start()
                log.info("PlaybackSession.start() returned normally")
            } catch {
                log.error("Playback failed: \(error)")
                await MainActor.run {
                    self.showError("Playback failed: \(error)")
                }
            }
        }
    }

    private func createDataSource() async throws -> any SeekableDataSource {
        let client = try await SMBClientFactory.createClient(
            host: source.host,
            share: source.share,
            username: source.user ?? "guest",
            password: source.password ?? ""
        )

        switch source.kind {
        case .iso:
            return SMBDataSource(client: client, path: source.path)
        case .videoTSDirectory:
            let catalog = try await VideoTSCatalog.fromSMBDirectory(
                client: client, path: source.path)
            let files = catalog.allFilesSorted.map { (name: $0.name, size: $0.size) }
            return VideoTSVirtualISO(
                client: client, basePath: source.path, files: files)
        }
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
            case .playPause:  session.map { $0.setPaused(!$0.isPaused) }
            default: super.pressesBegan(presses, with: event)
            }
        }
    }

    private func handleCommand(_ cmd: DVDRemoteCommand) {
        Task {
            try? await session?.handleRemoteCommand(cmd)
        }
    }

    private func showError(_ message: String) {
        let label = UILabel()
        label.text = message
        label.textColor = .white
        label.textAlignment = .center
        label.numberOfLines = 0
        label.frame = view.bounds.insetBy(dx: 40, dy: 40)
        label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(label)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        displayLink?.invalidate()
        displayLink = nil
        playbackTask?.cancel()
        session?.stop()
    }
}

extension PlayerViewController: PlaybackSessionDelegate {
    func playbackSessionDidStop(_ session: PlaybackSession) async {
        log.info("PlaybackSession stopped — popping view controller")
        await MainActor.run {
            _ = navigationController?.popViewController(animated: true)
        }
    }
}

// Stub navigator for builds without CDVDNavBridge
private final class StubPlaybackNavigator: DVDNavigatorProtocol, @unchecked Sendable {
    func send(_ command: DVDRemoteCommand) async throws {}
    func setAngle(_ angle: Int) async throws {}
    func getAngleInfo() async throws -> (current: Int, total: Int) { (1, 1) }
    func nextEvent() async throws -> DVDNavigationEvent { .stop }
}
