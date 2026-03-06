import Foundation

public protocol SMBClientProtocol: SMBDirectoryListable {
    func contents(atPath path: String, range: Range<UInt64>?) async throws -> Data
    func attributesOfItem(atPath path: String) async throws -> [URLResourceKey: Any]
}

public final class SMBDataSource: SeekableDataSource {
    private let client: SMBClientProtocol
    private let path: String

    public init(client: SMBClientProtocol, path: String) {
        self.client = client
        self.path = path
    }

    public func read(offset: Int64, length: Int) async throws -> Data {
        let start = UInt64(offset)
        let end = start + UInt64(length)
        return try await client.contents(atPath: path, range: start..<end)
    }

    public func fileSize() async throws -> Int64 {
        let attrs = try await client.attributesOfItem(atPath: path)
        guard let size = (attrs[.fileSizeKey] as? NSNumber)?.int64Value else {
            throw DVDSourceError.invalidPath(path)
        }
        return size
    }
}
