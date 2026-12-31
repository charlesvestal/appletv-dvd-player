#if DEBUG
import DVDNetwork
import Foundation

/// Files on this machine, for tests in the simulator.
struct LocalFiles: SMBFiles {
    func list(_ path: String) async throws -> [SMBItem] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey]
        return try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: path), includingPropertiesForKeys: keys).map {
            let values = try $0.resourceValues(forKeys: Set(keys))
            return SMBItem(name: $0.lastPathComponent, isDirectory: values.isDirectory ?? false, size: UInt64(values.fileSize ?? 0))
        }
    }

    func read(_ path: String, offset: UInt64, length: Int) async throws -> Data {
        let file = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { try? file.close() }
        try file.seek(toOffset: offset)
        return try file.read(upToCount: length) ?? Data()
    }

    func size(of path: String) async throws -> UInt64 {
        UInt64(try URL(fileURLWithPath: path).resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
    }
}
#endif
