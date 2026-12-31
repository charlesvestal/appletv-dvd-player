import Observation
import SwiftUI

/// What the bar at the bottom shows.
@MainActor @Observable
final class Transport {
    var title = ""
    var isVisible = false
    var isPaused = false
    /// Seconds.
    var elapsed = 0.0
    var duration = 0.0
    var chapterStarts: [Double] = []
    /// Where the viewer wants to go, before playback is there.
    var target: Double?

    var shown: Double { target ?? elapsed }

    /// From 0, or nil if the film has no chapters.
    var chapter: Int? {
        chapterStarts.count > 1 ? chapterStarts.lastIndex { $0 <= shown + 0.5 } : nil
    }
}

/// Title, chapter, time and progress.
struct TransportBar: View {
    let transport: Transport

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 20) {
                if transport.isPaused { Image(systemName: "pause.fill") }
                Text(transport.title).font(.headline).lineLimit(1)
                Spacer()
                if let chapter = transport.chapter {
                    Text("Chapter \(chapter + 1) of \(transport.chapterStarts.count)").foregroundStyle(.secondary)
                }
            }
            GeometryReader { geometry in
                let width = geometry.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.3)).frame(height: 12)
                    Capsule().fill(.white).frame(width: width * fraction(transport.shown), height: 12)
                    ForEach(transport.chapterStarts.dropFirst(), id: \.self) { start in
                        Rectangle().fill(.black.opacity(0.6)).frame(width: 3, height: 12).offset(x: width * fraction(start))
                    }
                    if transport.target != nil {
                        Capsule().fill(.white).frame(width: 8, height: 34).offset(x: width * fraction(transport.shown) - 4)
                    }
                }
            }
            .frame(height: 34)
            HStack {
                Text(transport.shown.clock)
                Spacer()
                if transport.isPaused, transport.target != nil {
                    Text("Press Play to go here").foregroundStyle(.secondary)
                    Spacer()
                }
                Text("-" + (transport.duration - transport.shown).clock)
            }
            .monospacedDigit()
        }
        .font(.callout)
        .foregroundStyle(.white)
        .padding(.horizontal, 80)
        .padding(.top, 140)
        .padding(.bottom, 60)
        .background { LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom) }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .ignoresSafeArea()
        .opacity(transport.isVisible ? 1 : 0)
        .animation(.easeInOut(duration: 0.25), value: transport.isVisible)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("transport")
    }

    private func fraction(_ time: Double) -> Double {
        transport.duration > 0 ? min(1, max(0, time / transport.duration)) : 0
    }
}
