import Foundation

/// Abstraction for reading DVD files, whether from a VIDEO_TS folder or an ISO image.
public protocol DVDFileProvider: Sendable {
    /// Read `length` bytes from the named file starting at `offset`.
    func readFile(name: String, offset: UInt64, length: Int) async throws -> Data

    /// Return the size in bytes of the named file.
    func fileSize(name: String) async throws -> UInt64

    /// List all files available from this provider.
    func listFiles() async throws -> [DVDFileEntry]
}

/// A file entry returned by `DVDFileProvider.listFiles()`.
public struct DVDFileEntry: Sendable, Equatable {
    public let name: String
    public let size: UInt64

    public init(name: String, size: UInt64) {
        self.name = name
        self.size = size
    }
}
