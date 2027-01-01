import DVDPlaybackCore
import SwiftUI

extension PictureMode {
    static let key = "pictureMode"
    static var saved: PictureMode { UserDefaults.standard.string(forKey: key).flatMap(PictureMode.init) ?? .original }

    var name: String {
        switch self {
        case .original: "Original"
        case .zoom: "Zoom"
        case .stretch: "Stretch"
        }
    }
}

/// Audio, subtitles, picture, angle and chapter, over the running film.
struct OptionsView: View {
    enum Action { case skipOpening, discMenu, close, done }

    let title: String
    let navigator: NativeDVDNavigator
    let session: PlaybackSession
    let perform: (Action) -> Void
    @State private var options = DiscOptions()
    @AppStorage(PictureMode.key) private var pictureMode = PictureMode.original

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            Spacer()
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.title3).bold()
                if options.chapterCount > 1 {
                    Text("Chapter \(options.chapter) of \(options.chapterCount)").foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 24) {
                if options.isInOpening {
                    Button { perform(.skipOpening) } label: { Label("Skip to Menu", systemImage: "forward.end") }
                }
                if options.canResume {
                    Button { send(.resume) } label: { Label("Resume Film", systemImage: "play.fill") }
                }
                if options.audioTracks.count > 1 {
                    picker("Audio", icon: "speaker.wave.2", value: audio, choices: options.audioTracks.map { ($0.id, $0.name) })
                }
                if !options.subtitleTracks.isEmpty {
                    picker("Subtitles", icon: "captions.bubble", value: subtitles,
                           choices: [(-1, "Off")] + options.subtitleTracks.map { ($0.id, $0.name) })
                }
                if !options.isInMenu {
                    Menu {
                        Picker("Picture", selection: $pictureMode) {
                            ForEach(PictureMode.allCases, id: \.self) { Text($0.name).tag($0) }
                        }
                    } label: {
                        Label("Picture", systemImage: "aspectratio")
                    }
                }
                if options.angleCount > 1 {
                    picker("Angle", icon: "video", value: angle,
                           choices: (1...options.angleCount).map { ($0, "Angle \($0)") })
                }
                if options.chapterCount > 1 {
                    picker("Chapter", icon: "list.number", value: chapter,
                           choices: (1...options.chapterCount).map { ($0, "Chapter \($0)") })
                }
                if !options.isInMenu {
                    Button { perform(.discMenu) } label: { Label("Disc Menu", systemImage: "opticaldisc") }
                }
                Button { perform(.close) } label: { Label("Close Disc", systemImage: "eject") }
            }
            .font(.callout)
        }
        .padding(80)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .background {
            LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom)
        }
        .ignoresSafeArea()
        .onAppear { options = navigator.options }
        .task {
            // The chapter changes while the film runs.
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                let new = navigator.options
                if new != options { options = new }
            }
        }
    }

    private func picker(_ name: String, icon: String, value: Binding<Int>, choices: [(id: Int, name: String)]) -> some View {
        Menu {
            Picker(name, selection: value) {
                ForEach(choices, id: \.id) { Text($0.name).tag($0.id) }
            }
        } label: {
            Label(name, systemImage: icon)
        }
    }

    private var audio: Binding<Int> {
        Binding { options.audioTrack ?? 0 } set: { change(navigator.selectAudioTrack, $0) }
    }

    private var subtitles: Binding<Int> {
        Binding { options.subtitleTrack ?? -1 } set: { number in change(navigator.selectSubtitleTrack, number < 0 ? nil : number) }
    }

    private var angle: Binding<Int> {
        Binding { options.angle } set: { number in
            Task {
                try? await session.switchAngle(to: number)
                options = navigator.options
            }
        }
    }

    private var chapter: Binding<Int> {
        Binding { options.chapter } set: { number in
            session.playChapter(number)
            perform(.done)
        }
    }

    private func change<Value>(_ select: (Value) -> Void, _ value: Value) {
        select(value)
        options = navigator.options
    }

    private func send(_ command: DVDRemoteCommand) {
        Task { try? await session.handleRemoteCommand(command) }
        perform(.done)
    }
}
