import DVDKit
import Foundation

/// What the viewer can choose at the current place on the disc.
public struct DiscOptions: Sendable, Equatable {
    public struct Track: Sendable, Equatable, Identifiable {
        /// Number for `select...Track`.
        public var id: Int
        /// Such as "English 5.1" or "French (commentary)".
        public var name: String
    }

    public init() {}

    public var isInMenu = false
    /// Whether the arrow keys move between buttons.
    public var hasButtons = false
    /// Whether a film waits behind the menu.
    public var canResume = false
    /// A menu is playing a part without buttons.
    public var isInOpening = false
    public var audioTracks: [Track] = []
    public var audioTrack: Int?
    public var subtitleTracks: [Track] = []
    /// Nil if subtitles are off.
    public var subtitleTrack: Int?
    public var angle = 1
    public var angleCount = 1
    public var chapter = 1
    public var chapterCount = 0
}

extension DiscOptions.Track {
    init(audio number: Int, attributes: AudioAttributes?) {
        var words = [Self.language(attributes?.languageCode) ?? "Track \(number + 1)"]
        if let attributes {
            switch attributes.channels {
            case 1: words.append("Mono")
            case 2: words.append("Stereo")
            case 6: words.append("5.1")
            case let count: words.append("\(count) channels")
            }
            if attributes.codingMode == .dts { words.append("DTS") }
        }
        var name = words.joined(separator: " ")
        switch attributes?.codeExtension {
        case 2: name += " (audio description)"
        case 3, 4: name += " (commentary)"
        default: break
        }
        self.init(id: number, name: name)
    }

    init(subtitles number: Int, attributes: SubpictureAttributes?) {
        var name = Self.language(attributes?.languageCode) ?? "Track \(number + 1)"
        switch attributes?.codeExtension ?? 0 {
        case 5...7: name += " (captions)"
        case 9: name += " (forced)"
        case 13...15: name += " (commentary)"
        default: break
        }
        self.init(id: number, name: name)
    }

    private static func language(_ code: String?) -> String? {
        guard let code = code?.trimmingCharacters(in: .whitespaces.union(.controlCharacters)), code.count == 2,
              // DVDs still use the old codes for Hebrew, Indonesian and Yiddish.
              let name = Locale(identifier: "en").localizedString(
                  forLanguageCode: ["iw": "he", "in": "id", "ji": "yi"][code.lowercased()] ?? code) else { return nil }
        return name.lowercased() == code.lowercased() ? nil : name
    }
}

extension Array where Element == DiscOptions.Track {
    /// Number tracks that would otherwise have the same name.
    func numbered() -> [Element] {
        var seen: [String: Int] = [:]
        return map { track in
            guard filter({ $0.name == track.name }).count > 1 else { return track }
            seen[track.name, default: 0] += 1
            return .init(id: track.id, name: "\(track.name) \(seen[track.name]!)")
        }
    }
}
