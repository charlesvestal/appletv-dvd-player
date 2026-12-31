import DVDKit
import DVDPlaybackCore
import Foundation

public struct SMBItem: Sendable, Equatable, Hashable {
    public var name: String
    public var isDirectory: Bool
    public var size: UInt64

    public init(name: String, isDirectory: Bool, size: UInt64) {
        self.name = name; self.isDirectory = isDirectory; self.size = size
    }
}

/// Read access to an SMB share. Paths have no leading slash.
public protocol SMBFiles: Sendable {
    func list(_ path: String) async throws -> [SMBItem]
    func read(_ path: String, offset: UInt64, length: Int) async throws -> Data
    func size(of path: String) async throws -> UInt64
}

/// Reads a VIDEO_TS folder on a share.
public actor SMBFolder: DVDFileProvider {
    private let share: any SMBFiles
    private let path: String
    /// By name in capitals. Read once, so a network error cannot look like a missing file.
    private var items: [String: SMBItem]?

    public init(share: any SMBFiles, path: String) {
        self.share = share
        self.path = path
    }

    private func item(_ name: String) async throws -> SMBItem {
        guard let item = try await loadItems()[name.uppercased()] else { throw SMBFolderError.fileNotFound(name) }
        return item
    }

    private func loadItems() async throws -> [String: SMBItem] {
        if let items { return items }
        let files = try await share.list(path).filter { !$0.isDirectory }.map { ($0.name.uppercased(), $0) }
        let result = Dictionary(files) { first, _ in first }
        items = result
        return result
    }

    public func readFile(name: String, offset: UInt64, length: Int) async throws -> Data {
        try await share.read(path + "/" + (try await item(name)).name, offset: offset, length: length)
    }

    public func fileSize(name: String) async throws -> UInt64 { try await item(name).size }

    public func listFiles() async throws -> [DVDFileEntry] {
        try await loadItems().values.map { DVDFileEntry(name: $0.name, size: $0.size) }
    }
}

public enum SMBFolderError: Error, Equatable {
    case fileNotFound(String)
}

/// Reads one file on a share, such as an ISO image.
public struct SMBFile: SeekableDataSource {
    private let share: any SMBFiles
    private let path: String

    public init(share: any SMBFiles, path: String) {
        self.share = share
        self.path = path
    }

    public func read(offset: Int64, length: Int) async throws -> Data {
        try await share.read(path, offset: UInt64(offset), length: length)
    }

    public func fileSize() async throws -> Int64 { Int64(try await share.size(of: path)) }
}

extension SMBFiles {
    /// Open a VIDEO_TS folder, a folder that contains one, the VIDEO_TS.IFO in it, or an ISO image.
    public func openDisc(_ path: String) async throws -> any DVDFileProvider {
        if path.lowercased().hasSuffix(".iso") { return try await ISOImage(source: SMBFile(share: self, path: path)) }
        if path.lowercased().hasSuffix("/video_ts.ifo") {
            return SMBFolder(share: self, path: String(path.dropLast("/video_ts.ifo".count)))
        }
        let inner = try await list(path).first { $0.isDirectory && $0.name.uppercased() == "VIDEO_TS" }
        return SMBFolder(share: self, path: inner.map { path + "/" + $0.name } ?? path)
    }
}
