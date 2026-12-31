import DVDKit
import DVDPlaybackCore
import Foundation

/// Where the viewer stopped in a film.
struct SavedPlace: Codable, Identifiable {
    var location: Location
    var title: String
    /// Seconds.
    var elapsed: Double
    var duration: Double
    var bookmark: DVDBookmark
    var date = Date()

    var id: Location { location }
    var disc: Disc { Disc(location: location, title: title) }
    var progress: String { "\(elapsed.clock) of \(duration.clock)" }
}

extension Library {
    /// Films shorter than this are clips, where nobody needs to continue. Seconds.
    private static let shortest = 600.0
    /// Time at the start and at the end that does not count.
    private static let edge = 60.0

    func savedPlace(for location: Location) -> SavedPlace? { places.first { $0.location == location } }

    func savePlace(_ place: PlaybackSession.Place, of disc: Disc) {
        guard let bookmark = place.bookmark, place.duration >= Self.shortest, place.elapsed >= Self.edge else { return }
        forgetPlace(of: disc.location)
        // Near the end the film counts as finished.
        guard place.duration - place.elapsed > Self.edge else { return }
        places.insert(SavedPlace(location: disc.location, title: disc.title, elapsed: place.elapsed,
                                 duration: place.duration, bookmark: bookmark), at: 0)
        places = Array(places.prefix(50))
    }

    func forgetPlace(of location: Location) { places.removeAll { $0.location == location } }
}

extension Double {
    /// Seconds as 1:02:03 or 2:03.
    var clock: String {
        let total = Int(max(0, self))
        let (hours, minutes, seconds) = (total / 3600, total / 60 % 60, total % 60)
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, seconds) : String(format: "%d:%02d", minutes, seconds)
    }
}
