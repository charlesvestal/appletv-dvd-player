import Foundation

public enum DVDSourceKind: Equatable, Sendable {
    case videoTSDirectory
    case iso
}

public struct DVDSource: Equatable, Sendable {
    public let kind: DVDSourceKind
    public let host: String
    public let share: String
    public let path: String
    public let user: String?
    public let password: String?

    public var serverURL: URL {
        URL(string: "smb://\(host)")!
    }

    public init(kind: DVDSourceKind, host: String, share: String, path: String, user: String? = nil, password: String? = nil) {
        self.kind = kind
        self.host = host
        self.share = share
        self.path = path
        self.user = user
        self.password = password
    }

    public init?(string: String) {
        guard let url = URL(string: string) else { return nil }
        try? self.init(url: url)
    }

    public init(url: URL) throws {
        guard url.scheme == "smb" else {
            throw DVDSourceError.unsupportedScheme(url.scheme ?? "nil")
        }
        guard let host = url.host, !host.isEmpty else {
            throw DVDSourceError.missingHost
        }

        self.host = host
        self.user = url.user
        self.password = url.password

        let components = url.pathComponents.filter { $0 != "/" }
        guard components.count >= 2 else {
            throw DVDSourceError.invalidPath(url.path)
        }

        self.share = components[0]
        self.path = components.dropFirst().joined(separator: "/")
            + (url.absoluteString.hasSuffix("/") ? "/" : "")

        if url.pathExtension.lowercased() == "iso" {
            self.kind = .iso
        } else if url.path.uppercased().contains("VIDEO_TS") {
            self.kind = .videoTSDirectory
        } else {
            throw DVDSourceError.unrecognizedFormat(url.path)
        }
    }
}

public enum DVDSourceError: Error {
    case unsupportedScheme(String)
    case missingHost
    case invalidPath(String)
    case unrecognizedFormat(String)
}
