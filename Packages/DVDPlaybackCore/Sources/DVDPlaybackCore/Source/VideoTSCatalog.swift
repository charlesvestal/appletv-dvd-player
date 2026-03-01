import Foundation

public struct VideoTSCatalog: Sendable {
    public struct FileEntry: Sendable {
        public let name: String
        public let size: Int64
        public init(name: String, size: Int64) { self.name = name; self.size = size }
    }

    private let files: [String: FileEntry]

    public var ifoFiles: [FileEntry] {
        files.values.filter { $0.name.uppercased().hasSuffix(".IFO") }
    }

    public var vobFiles: [FileEntry] {
        files.values.filter { $0.name.uppercased().hasSuffix(".VOB") }
    }

    public init(entries: [FileEntry]) {
        let dvdFiles = entries.filter {
            let upper = $0.name.uppercased()
            return upper.hasSuffix(".IFO") || upper.hasSuffix(".VOB") || upper.hasSuffix(".BUP")
        }
        self.files = Dictionary(uniqueKeysWithValues: dvdFiles.map { ($0.name.uppercased(), $0) })
    }

    public func contains(_ name: String) -> Bool {
        files[name.uppercased()] != nil
    }

    public static func fromSMBDirectory(
        client: SMBDirectoryListable, path: String
    ) async throws -> VideoTSCatalog {
        let items = try await client.contentsOfDirectory(atPath: path)
        let entries = items.compactMap { item -> FileEntry? in
            guard let name = item[.nameKey] as? String,
                  let size = (item[.fileSizeKey] as? NSNumber)?.int64Value else { return nil }
            return FileEntry(name: name, size: size)
        }
        return VideoTSCatalog(entries: entries)
    }
}

public protocol SMBDirectoryListable: Sendable {
    func contentsOfDirectory(atPath path: String) async throws -> [[URLResourceKey: Any]]
}
