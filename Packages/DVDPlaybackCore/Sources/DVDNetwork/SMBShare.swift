@preconcurrency import AMSMB2
import Foundation
import os

private let log = Logger(subsystem: "com.dvdplayer", category: "SMB")

public struct SMBLogin: Codable, Sendable, Equatable, Hashable {
    public var host: String
    public var user: String
    public var password: String

    public init(host: String, user: String, password: String) {
        self.host = host; self.user = user; self.password = password
    }

    fileprivate func makeManager() throws -> SMB2Manager {
        var parts = URLComponents()
        parts.scheme = "smb"
        // "nas.local:4450" has a port. IPv6 addresses have more than one colon.
        let pieces = host.split(separator: ":")
        if pieces.count == 2, let port = Int(pieces[1]) {
            parts.host = String(pieces[0])
            parts.port = port
        } else {
            parts.host = host
        }
        let name = user.isEmpty ? "guest" : user
        guard let url = parts.url, let manager = SMB2Manager(
            url: url, credential: URLCredential(user: name, password: password, persistence: .none)) else {
            throw URLError(.badURL)
        }
        manager.timeout = 10
        return manager
    }

    /// Names of the shares on the server.
    public func shares() async throws -> [String] {
        let manager = try makeManager()
        return try await withTimeout { try await manager.listShares().map(\.name) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

/// Looking up the server can wait forever, for example while the system asks whether the app
/// may use the local network. The work itself cannot be cancelled, so it is left behind.
func withTimeout<T: Sendable>(_ limit: Duration = .seconds(15),
                              _ work: @escaping @Sendable () async throws -> T) async throws -> T {
    let (results, continuation) = AsyncThrowingStream<T, any Error>.makeStream()
    Task {
        do {
            continuation.yield(try await work())
            continuation.finish()
        } catch { continuation.finish(throwing: error) }
    }
    let timer = Task {
        try await Task.sleep(for: limit)
        continuation.finish(throwing: URLError(.timedOut))
    }
    defer { timer.cancel() }
    for try await result in results { return result }
    throw CancellationError()
}

/// Problems that trying again does not solve.
public enum SMBProblem: Sendable, Equatable {
    case wrongPassword, noAccess, noSuchShare, serverNotFound

    /// The library reports these with unrelated error codes, so the reason text has to tell.
    public init?(_ error: any Error) {
        let reason = (error as NSError).localizedFailureReason ?? ""
        if reason.contains("LOGON_FAILURE") || reason.contains("ACCOUNT_") { self = .wrongPassword }
        else if reason.contains("ACCESS_DENIED") { self = .noAccess }
        else if reason.contains("BAD_NETWORK_NAME") { self = .noSuchShare }
        else if reason.contains("Can not resolve") { self = .serverNotFound }
        else { return nil }
    }
}

/// A connection to a share. It connects again by itself after the network was away, for
/// example when the Apple TV wakes up.
public actor SMBShare: SMBFiles {
    private let login: SMBLogin
    private let name: String
    private var manager: SMB2Manager?
    private var connecting: Task<SMB2Manager, Error>?

    public init(login: SMBLogin, name: String) {
        self.login = login
        self.name = name
    }

    /// Several reads can need a connection at once. They share the attempt.
    private func connected() async throws -> SMB2Manager {
        if let manager { return manager }
        let task = connecting ?? Task { [login, name] in
            let manager = try login.makeManager()
            try await withTimeout { try await manager.connectShare(name: name) }
            return manager
        }
        connecting = task
        defer { connecting = nil }
        let result = try await task.value
        manager = result
        return result
    }

    private func perform<T: Sendable>(_ work: @Sendable (SMB2Manager) async throws -> T) async throws -> T {
        var delay = Duration.milliseconds(250)
        for attempt in 1... {
            var used: SMB2Manager?
            do {
                let manager = try await connected()
                used = manager
                return try await work(manager)
            } catch {
                guard attempt < 5, Self.canRetry(error) else { throw error }
                log.error("Attempt \(attempt) failed, connecting again: \(error)")
                if let used, used === manager { manager = nil }
                try await Task.sleep(for: delay)
                delay *= 2
            }
        }
        fatalError("unreachable")
    }

    private static func canRetry(_ error: any Error) -> Bool {
        if error is CancellationError || error is URLError { return false }
        if SMBProblem(error) != nil { return false }
        let permanent: [POSIXErrorCode] = [.ENOENT, .EACCES, .EPERM, .ENOTDIR, .EISDIR, .EINVAL, .ECONNREFUSED, .EAUTH]
        return !permanent.contains { (error as? POSIXError)?.code == $0 }
    }

    // MARK: - SMBFiles

    public func list(_ path: String) async throws -> [SMBItem] {
        try await perform { manager in
            try await manager.contentsOfDirectory(atPath: path).compactMap { item in
                guard let name = item[.nameKey] as? String, name != ".", name != ".." else { return nil }
                return SMBItem(name: name, isDirectory: item[.isDirectoryKey] as? Bool ?? false,
                               size: (item[.fileSizeKey] as? NSNumber)?.uint64Value ?? 0)
            }
        }
    }

    public func read(_ path: String, offset: UInt64, length: Int) async throws -> Data {
        try await perform { try await $0.contents(atPath: path, range: offset..<(offset + UInt64(length)), progress: nil) }
    }

    public func size(of path: String) async throws -> UInt64 {
        try await perform { manager in
            guard let size = try await manager.attributesOfItem(atPath: path)[.fileSizeKey] as? NSNumber else {
                throw POSIXError(.ENOENT)
            }
            return size.uint64Value
        }
    }
}
