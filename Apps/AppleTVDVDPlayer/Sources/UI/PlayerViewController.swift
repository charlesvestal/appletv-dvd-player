import UIKit

final class PlayerViewController: UIViewController {
    private let source: DVDSource
    private var session: PlaybackSession?
    private var playbackTask: Task<Void, Never>?

    #if canImport(MetalKit)
    private var renderer: DVDVideoRenderer?
    #endif

    init(source: DVDSource) {
        self.source = source
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        #if canImport(MetalKit)
        do {
            let r = try DVDVideoRenderer()
            self.renderer = r
            r.metalView.frame = view.bounds
            r.metalView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(r.metalView)
        } catch {
            showError("Metal init failed: \(error)")
        }
        #endif

        // Show loading indicator
        let spinner = UIActivityIndicatorView(style: .large)
        spinner.center = view.center
        spinner.tag = 999
        spinner.startAnimating()
        view.addSubview(spinner)

        startPlayback()
    }

    private func startPlayback() {
        playbackTask = Task { [weak self] in
            guard let self else { return }
            do {
                // Build the data source from SMB
                let dataSource = try await self.createDataSource()

                // Create navigator and decoder
                #if canImport(CDVDNavBridge) && canImport(CFFmpegBridge)
                let navigator = try LiveDVDNavigator(dataSource: dataSource)
                let decoder = try LiveDVDDecoder()
                #else
                // Fallback for builds without C bridges
                let navigator = StubPlaybackNavigator()
                let decoder = DVDDecoder()
                #endif

                let audio = DVDAudioOutput()
                let session = PlaybackSession(navigator: navigator, decoder: decoder, audioOutput: audio)
                session.delegate = self
                self.session = session

                await MainActor.run {
                    self.view.viewWithTag(999)?.removeFromSuperview()
                }

                try await session.start()
            } catch {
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
        // The SMBDataSource provides random-access reads over SMB.
        // dvdnav will handle sector-level reading through its stream callbacks.
        return SMBDataSource(client: client, path: source.path)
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
        playbackTask?.cancel()
        session?.stop()
    }
}

extension PlayerViewController: PlaybackSessionDelegate {
    func playbackSession(_ session: PlaybackSession, didDecodeVideoFrame frame: VideoFrame) async {
        #if canImport(MetalKit)
        await MainActor.run {
            try? renderer?.render(frame: frame)
        }
        #endif
    }

    func playbackSessionDidStop(_ session: PlaybackSession) async {
        await MainActor.run {
            navigationController?.popViewController(animated: true)
        }
    }

    func playbackSessionDidEnterMenu(_ session: PlaybackSession) async {
        // Could update UI to show menu navigation hints
    }
}

// Stub navigator for builds without CDVDNavBridge
private final class StubPlaybackNavigator: DVDNavigatorProtocol, @unchecked Sendable {
    func send(_ command: DVDRemoteCommand) async throws {}
    func setAngle(_ angle: Int) async throws {}
    func getAngleInfo() async throws -> (current: Int, total: Int) { (1, 1) }
    func nextEvent() async throws -> DVDNavigationEvent { .stop }
}
