import DVDNetwork
import Foundation
import Observation
import Security

/// A folder on a server.
struct Location: Codable, Hashable {
    var host: String
    /// Nil for the list of shares.
    var share: String?
    /// Empty for the top folder of the share.
    var path = ""

    var title: String { path.split(separator: "/").last.map(String.init) ?? share ?? host }

    func appending(_ name: String) -> Location {
        if share == nil { return Location(host: host, share: name) }
        return Location(host: host, share: share, path: path.isEmpty ? name : path + "/" + name)
    }
}

/// A disc to play.
struct Disc: Hashable {
    var location: Location
    var title: String
}

/// Saved servers and the folder that was open last.
@MainActor @Observable
final class Library {
    private(set) var logins: [SMBLogin]
    /// Folders from the server list to the one on screen.
    var path: [Location] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(path), forKey: "path") }
    }
    /// Films to continue, the latest first.
    var places: [SavedPlace] = [] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(places), forKey: "places") }
    }
    @ObservationIgnored private var shares: [Location: SMBShare] = [:]

    init() {
        logins = Keychain.load()
        path = UserDefaults.standard.data(forKey: "path")
            .flatMap { try? JSONDecoder().decode([Location].self, from: $0) } ?? []
        places = UserDefaults.standard.data(forKey: "places")
            .flatMap { try? JSONDecoder().decode([SavedPlace].self, from: $0) } ?? []
        #if DEBUG
        importLogin(ProcessInfo.processInfo.environment)
        #endif
        if let host = path.first?.host, login(for: host) == nil { path = [] }
    }

    func login(for host: String) -> SMBLogin? {
        logins.first { $0.host.caseInsensitiveCompare(host) == .orderedSame }
    }

    func save(_ login: SMBLogin) {
        logins.removeAll { $0.host.caseInsensitiveCompare(login.host) == .orderedSame }
        shares = shares.filter { $0.key.host != login.host }
        logins.append(login)
        Keychain.save(logins)
    }

    func remove(_ host: String) {
        logins.removeAll { $0.host.caseInsensitiveCompare(host) == .orderedSame }
        places.removeAll { place in login(for: place.location.host) == nil }
        shares = shares.filter { $0.key.host != host }
        Keychain.save(logins)
    }

    /// The connection for a location. Folders of one share use the same one.
    func share(for location: Location) -> SMBShare? {
        guard let name = location.share, let login = login(for: location.host) else { return nil }
        let key = Location(host: location.host, share: name)
        if let share = shares[key] { return share }
        let share = SMBShare(login: login, name: name)
        shares[key] = share
        return share
    }

    #if DEBUG
    /// Lets tools/run-on-apple-tv.sh sign in, so there is no password to type on the TV.
    private func importLogin(_ environment: [String: String]) {
        guard let host = environment["NAS_HOST"], let user = environment["NAS_USER"],
              let password = environment["NAS_PASSWORD"] else { return }
        save(SMBLogin(host: host, user: user, password: password))
        guard let share = environment["NAS_SHARE"], !share.isEmpty else { return }
        var location = Location(host: host)
        path = [location]
        for name in [share] + (environment["NAS_FOLDER"] ?? "").split(separator: "/").map(String.init) {
            location = location.appending(name)
            path.append(location)
        }
    }
    #endif
}

/// Keeps the servers with their passwords.
private enum Keychain {
    private static var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "servers", kSecAttrAccount: "smb"]
    }

    static func load() -> [SMBLogin] {
        var result: CFTypeRef?
        let request = query.merging([kSecReturnData: true]) { $1 }
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return [] }
        return (try? JSONDecoder().decode([SMBLogin].self, from: data)) ?? []
    }

    static func save(_ logins: [SMBLogin]) {
        SecItemDelete(query as CFDictionary)
        guard !logins.isEmpty, let data = try? JSONEncoder().encode(logins) else { return }
        let item = query.merging([kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlock]) { $1 }
        SecItemAdd(item as CFDictionary, nil)
    }
}
