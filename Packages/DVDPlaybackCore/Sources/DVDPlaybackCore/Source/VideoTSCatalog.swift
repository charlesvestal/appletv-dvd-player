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


    /// All DVD files in canonical disc order (IFO, VOB, BUP per title set).
    public var allFilesSorted: [FileEntry] {
        files.values.sorted { lhs, rhs in
            dvdFileOrder(lhs.name) < dvdFileOrder(rhs.name)
        }
    }

    /// Returns a sort key tuple for DVD canonical ordering.
    private func dvdFileOrder(_ name: String) -> (Int, Int, Int, Int) {
        let upper = name.uppercased()
        // VIDEO_TS files come first (group 0), VTS_xx files after (group 1)
        let group: Int
        let titleSet: Int
        let part: Int
        let ext: Int

        if upper.hasPrefix("VIDEO_TS") {
            group = 0
            titleSet = 0
            part = 0
        } else {
            group = 1
            // Parse VTS_XX_Y from the filename
            let digits = upper.drop(while: { !$0.isNumber })
            let components = digits.split(separator: "_")
            titleSet = components.count > 0 ? (Int(components[0]) ?? 0) : 0
            part = components.count > 1 ? (Int(components[1].prefix(while: \.isNumber)) ?? 0) : 0
        }

        if upper.hasSuffix(".IFO") { ext = 0 }
        else if upper.hasSuffix(".VOB") { ext = 1 }
        else { ext = 2 } // .BUP

        return (group, titleSet, ext, part)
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
