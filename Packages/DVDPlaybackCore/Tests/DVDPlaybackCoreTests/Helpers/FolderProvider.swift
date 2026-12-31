import DVDKit
import Foundation

/// Reads a VIDEO_TS folder on disk.
struct FolderProvider: DVDFileProvider {
    let folder: URL

    func readFile(name: String, offset: UInt64, length: Int) async throws -> Data {
        let handle = try FileHandle(forReadingFrom: folder.appendingPathComponent(name))
        defer { try? handle.close() }
        try handle.seek(toOffset: offset)
        return try handle.read(upToCount: length) ?? Data()
    }

    func fileSize(name: String) async throws -> UInt64 {
        let attributes = try FileManager.default.attributesOfItem(
            atPath: folder.appendingPathComponent(name).resolvingSymlinksInPath().path)
        return attributes[.size] as! UInt64
    }

    func listFiles() async throws -> [DVDFileEntry] {
        var entries: [DVDFileEntry] = []
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            entries.append(DVDFileEntry(name: name, size: try await fileSize(name: name)))
        }
        return entries
    }
}
