import Foundation
import DVDKit

/// Bridges SMBClientProtocol to DVDKit's DVDFileProvider for reading DVD files over SMB.
public struct SMBDVDFileProvider: DVDFileProvider, @unchecked Sendable {
    private let client: SMBClientProtocol
    private let basePath: String

    public init(client: SMBClientProtocol, basePath: String) {
        self.client = client
        self.basePath = basePath
    }

    public func readFile(name: String, offset: UInt64, length: Int) async throws -> Data {
        let path = basePath + "/" + name
        let start = offset
        let end = offset + UInt64(length)
        return try await client.contents(atPath: path, range: start..<end)
    }

    public func fileSize(name: String) async throws -> UInt64 {
        let path = basePath + "/" + name
        let attrs = try await client.attributesOfItem(atPath: path)
        guard let size = (attrs[.fileSizeKey] as? NSNumber)?.uint64Value else {
            throw SMBDVDFileProviderError.cannotDetermineFileSize(name)
        }
        return size
    }

    public func listFiles() async throws -> [DVDFileEntry] {
        let items = try await client.contentsOfDirectory(atPath: basePath)
        return items.compactMap { attrs -> DVDFileEntry? in
            guard let name = attrs[.nameKey] as? String,
                  let size = (attrs[.fileSizeKey] as? NSNumber)?.uint64Value else {
                return nil
            }
            let upper = name.uppercased()
            guard upper.hasSuffix(".IFO") || upper.hasSuffix(".VOB") || upper.hasSuffix(".BUP") else {
                return nil
            }
            return DVDFileEntry(name: name, size: size)
        }
    }
}

public enum SMBDVDFileProviderError: Error {
    case cannotDetermineFileSize(String)
}
