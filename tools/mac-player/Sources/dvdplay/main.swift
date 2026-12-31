// Plays a VIDEO_TS folder in a window, with the same code as the tvOS app.
//   swift run --package-path tools/mac-player dvdplay <VIDEO_TS folder> [title]
// Keys: arrows, return, m or escape = menu, space = pause, a = next angle.

import AppKit
import AVFoundation
import DVDKit
import DVDPlaybackCore

struct FolderProvider: DVDFileProvider {
    let folder: URL

    func readFile(name: String, offset: UInt64, length: Int) async throws -> Data {
        let handle = try FileHandle(forReadingFrom: folder.appendingPathComponent(name))
        defer { try? handle.close() }
        try handle.seek(toOffset: offset)
        return try handle.read(upToCount: length) ?? Data()
    }

    func fileSize(name: String) async throws -> UInt64 {
        let path = folder.appendingPathComponent(name).resolvingSymlinksInPath().path
        return try FileManager.default.attributesOfItem(atPath: path)[.size] as? UInt64 ?? 0
    }

    func listFiles() async throws -> [DVDFileEntry] {
        var entries: [DVDFileEntry] = []
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            entries.append(DVDFileEntry(name: name, size: try await fileSize(name: name)))
        }
        return entries
    }
}

final class PlayerView: NSView {
    private let player: PlayerLayer
    var onKey: ((NSEvent) -> Bool)?
    var selectedButton: (() -> Int)?

    init(output: SampleBufferOutput) {
        player = PlayerLayer(output: output)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = .black
        layer?.addSublayer(player)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    override func layout() {
        super.layout()
        player.frame = bounds
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        displayLink(target: self, selector: #selector(update)).add(to: .main, forMode: .common)
    }

    @objc private func update() { player.update(selectedButton: selectedButton?() ?? 0) }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true { super.keyDown(with: event) }
    }
}

@MainActor
final class Player: NSObject, NSApplicationDelegate, PlaybackSessionDelegate {
    private let folder: URL
    private let title: Int?
    private let output = SampleBufferOutput()
    private var window: NSWindow?
    private var session: PlaybackSession?

    init(folder: URL, title: Int?) {
        self.folder = folder
        self.title = title
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let view = PlayerView(output: output)
        view.onKey = { [weak self] in self?.handle($0) ?? false }
        view.selectedButton = { [weak self] in self?.session?.selectedButton ?? 0 }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 720),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = folder.deletingLastPathComponent().lastPathComponent
        window.contentView = view
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        self.window = window
        NSApp.activate()

        let folder = folder, title = title, output = output
        Task.detached {
            do {
                let navigator = try await NativeDVDNavigator(provider: FolderProvider(folder: folder))
                if let title { navigator.playTitle(title) }
                let session = PlaybackSession(navigator: navigator, decoder: try LiveDVDDecoder(), output: output)
                await MainActor.run {
                    session.delegate = self
                    self.session = session
                }
                try await session.start()
            } catch {
                print("Playback failed: \(error)")
                exit(1)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    nonisolated func playbackSessionDidStop(_ session: PlaybackSession) async {
        await MainActor.run { NSApp.terminate(nil) }
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard let session else { return false }
        func send(_ command: DVDRemoteCommand) { Task { try? await session.handleRemoteCommand(command) } }
        switch event.keyCode {
        case 126: send(.up)
        case 125: send(.down)
        case 123: send(.left)
        case 124: send(.right)
        case 36, 76: send(.select)
        case 53, 46: send(.menu)
        case 49: session.setPaused(!session.isPaused)
        case 0:
            Task {
                guard let angles = try? await session.getAngleInfo() else { return }
                try? await session.switchAngle(to: angles.current % angles.total + 1)
            }
        default: return false
        }
        return true
    }
}

guard CommandLine.arguments.count >= 2 else {
    print("Usage: dvdplay <VIDEO_TS folder> [title]")
    exit(2)
}
let player = Player(folder: URL(fileURLWithPath: CommandLine.arguments[1]),
                    title: CommandLine.arguments.count > 2 ? Int(CommandLine.arguments[2]) : nil)
NSApplication.shared.setActivationPolicy(.regular)
NSApplication.shared.delegate = player
NSApplication.shared.run()
