import SwiftUI

/// What the remote does, and the licenses.
struct HelpView: View {
    @State private var showsLicense = false

    private static let controls = [
        ("arrow.left.and.right", "Left, right", "Skip 10 seconds. Hold to skip a chapter. Right also skips the opening of a disc menu."),
        ("circle.circle", "Select", "Sound, subtitles, picture, angle and chapters. Hold for these in a disc menu."),
        ("playpause", "Play/Pause", "Pause. Then press or swipe left and right to choose a time, and press Play to go there."),
        ("chevron.backward", "Back", "Go up one level: from the film to its menu, and on to the list."),
        ("playpause.fill", "Hold Play/Pause", "Return to the list from anywhere."),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 34) {
            Text("The Remote").font(.title2).bold()
            ForEach(Self.controls, id: \.1) { icon, name, text in
                HStack(alignment: .firstTextBaseline, spacing: 30) {
                    Image(systemName: icon).frame(width: 60)
                    Text(name).bold().frame(width: 330, alignment: .leading)
                    Text(text).foregroundStyle(.secondary)
                }
            }
            Text("This app plays unencrypted DVDs: ISO images and VIDEO_TS folders.")
                .foregroundStyle(.secondary)
                .padding(.top, 20)
            Text("If movement is not smooth, turn on Match Frame Rate in the Apple TV’s Settings, under Video and Audio, Match Content.")
                .foregroundStyle(.secondary)
            Button("Licenses") { showsLicense = true }
        }
        .font(.callout)
        .padding(80)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        .fullScreenCover(isPresented: $showsLicense) { LicenseView() }
    }
}

private struct LicenseView: View {
    private static let introduction = """
        This app uses these libraries under the GNU Lesser General Public License, version 2.1. \
        Each is a separate framework in the app, and you may replace it with your own version.

        FFmpeg 7.1.3, ffmpeg.org. Copyright the FFmpeg developers.
        AMSMB2 4.0.3, github.com/amosavian/AMSMB2. Copyright Amir Abbas Mousavian.
        libsmb2, github.com/sahlberg/libsmb2. Copyright Ronnie Sahlberg. Part of the AMSMB2 framework.

        The exact source of each library, how it was built and how to replace it:
        github.com/charlesvestal/appletv-dvd-player

        This software is based in part on the work of the Independent JPEG Group.
        """

    private let paragraphs: [String] = {
        let url = Bundle.main.url(forResource: "LGPL-2.1", withExtension: "txt")
        let license = url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        return [introduction] + license.components(separatedBy: "\n\n").filter { !$0.allSatisfy(\.isWhitespace) }
    }()

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                // Scrolling on tvOS follows the focus, so every paragraph can have it.
                ForEach(paragraphs.indices, id: \.self) { Paragraph(text: paragraphs[$0]) }
            }
            .padding(80)
        }
        .background(.black)
    }

    private struct Paragraph: View {
        let text: String
        @FocusState private var isFocused: Bool

        var body: some View {
            Text(text)
                .font(.caption)
                .foregroundStyle(isFocused ? .primary : .secondary)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .focusable()
                .focused($isFocused)
        }
    }
}
