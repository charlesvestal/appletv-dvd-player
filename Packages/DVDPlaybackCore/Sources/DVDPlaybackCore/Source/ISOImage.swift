import DVDKit
import Foundation

/// Reads the DVD files inside an ISO image. Supports ISO 9660 and UDF 1.02, the two file
/// systems that DVD-Video uses.
public final class ISOImage: DVDFileProvider {
    /// A part of a file, in bytes from the start of the image.
    struct Extent: Equatable { var offset: Int64; var length: Int64 }
    struct Entry { var name: String; var isDirectory: Bool; var extents: [Extent] }

    private let source: any SeekableDataSource
    /// By name in capitals.
    private let files: [String: [Extent]]
    private static let sector: Int64 = 2048

    public init(source: any SeekableDataSource) async throws {
        self.source = source
        let reader = Reader(source: source)
        for open in [Self.openISO9660, Self.openUDF] {
            guard let list = try await open(reader), let files = try await Self.findDVD(list) else { continue }
            self.files = files
            return
        }
        throw ISOImageError.noDVD
    }

    // MARK: - DVDFileProvider

    public func readFile(name: String, offset: UInt64, length: Int) async throws -> Data {
        guard let extents = files[name.uppercased()] else { throw ISOImageError.fileNotFound(name) }
        var result = Data()
        var skip = Int64(offset), rest = Int64(length)
        for extent in extents where rest > 0 {
            if skip >= extent.length { skip -= extent.length; continue }
            let count = min(rest, extent.length - skip)
            let data = try await source.read(offset: extent.offset + skip, length: Int(count))
            result += data
            guard data.count == Int(count) else { break }
            rest -= count
            skip = 0
        }
        return result
    }

    public func fileSize(name: String) async throws -> UInt64 {
        guard let extents = files[name.uppercased()] else { throw ISOImageError.fileNotFound(name) }
        return UInt64(extents.reduce(0) { $0 + $1.length })
    }

    public func listFiles() async throws -> [DVDFileEntry] {
        files.map { DVDFileEntry(name: $0.key, size: UInt64($0.value.reduce(0) { $0 + $1.length })) }
    }

    // MARK: - Finding the DVD

    /// Lists a directory, or the root for nil.
    private typealias Lister = (Entry?) async throws -> [Entry]

    /// Look for VIDEO_TS in the root, then one level down.
    private static func findDVD(_ list: Lister) async throws -> [String: [Extent]]? {
        let root = try await list(nil)
        func files(_ entries: [Entry]) -> [String: [Extent]]? {
            let files = entries.filter { !$0.isDirectory }.map { ($0.name.uppercased(), $0.extents) }
            let result = Dictionary(files) { first, _ in first }
            return result["VIDEO_TS.IFO"] == nil ? nil : result
        }
        func videoTS(_ entries: [Entry]) -> Entry? {
            entries.first { $0.isDirectory && $0.name.uppercased() == "VIDEO_TS" }
        }
        if let folder = videoTS(root), let found = files(try await list(folder)) { return found }
        if let found = files(root) { return found }
        for folder in root where folder.isDirectory {
            if let inner = videoTS(try await list(folder)), let found = files(try await list(inner)) { return found }
        }
        return nil
    }

    private struct Reader {
        let source: any SeekableDataSource

        /// Nil at the end of the image.
        func read(_ offset: Int64, _ length: Int64) async throws -> Bytes? {
            guard offset >= 0, length > 0, length <= 16 << 20 else { return nil }
            let data = try await source.read(offset: offset, length: Int(length))
            return data.count == Int(length) ? Bytes(data: [UInt8](data)) : nil
        }

        func read(_ extents: [Extent]) async throws -> Bytes {
            var all: [UInt8] = []
            for extent in extents { all += try await read(extent.offset, extent.length)?.data ?? [] }
            return Bytes(data: all)
        }
    }

    /// Little-endian values. Reading past the end gives zeros, so damaged images cannot crash.
    private struct Bytes {
        var data: [UInt8]
        func u8(_ offset: Int) -> Int { data.indices.contains(offset) ? Int(data[offset]) : 0 }
        func u16(_ offset: Int) -> Int { u8(offset) | u8(offset + 1) << 8 }
        func u32(_ offset: Int) -> Int64 { Int64(u16(offset) | u16(offset + 2) << 16) }
        func slice(_ offset: Int, _ count: Int) -> [UInt8] {
            guard offset >= 0, count > 0, offset + count <= data.count else { return [] }
            return Array(data[offset..<(offset + count)])
        }
    }

    // MARK: - ISO 9660

    private static func openISO9660(_ reader: Reader) async throws -> Lister? {
        for number in 16..<Int64(32) {
            guard let descriptor = try await reader.read(number * sector, sector),
                  descriptor.slice(1, 5) == Array("CD001".utf8), descriptor.u8(0) != 255 else { return nil }
            guard descriptor.u8(0) == 1 else { continue }
            let root = [Extent(offset: descriptor.u32(156 + 2) * sector, length: descriptor.u32(156 + 10))]
            return { folder in parseISO9660(try await reader.read(folder?.extents ?? root)) }
        }
        return nil
    }

    private static func parseISO9660(_ data: Bytes) -> [Entry] {
        var entries: [Entry] = []
        var position = 0
        var continues = false
        while position < data.data.count {
            let size = data.u8(position)
            guard size >= 34 else {
                // Records do not cross sectors. The rest of this one is empty.
                position = (position / 2048 + 1) * 2048
                continue
            }
            defer { position += size }
            let nameBytes = data.slice(position + 33, data.u8(position + 32))
            guard nameBytes != [0], nameBytes != [1] else { continue } // This folder and its parent
            var name = String(decoding: nameBytes, as: UTF8.self)
            if let version = name.firstIndex(of: ";") { name = String(name[..<version]) }
            let extent = Extent(offset: data.u32(position + 2) * sector, length: data.u32(position + 10))
            // Large files can have several records in a row.
            if continues, let last = entries.indices.last, entries[last].name == name {
                entries[last].extents.append(extent)
            } else {
                entries.append(Entry(name: name, isDirectory: data.u8(position + 25) & 2 != 0, extents: [extent]))
            }
            continues = data.u8(position + 25) & 0x80 != 0
        }
        return entries
    }

    // MARK: - UDF

    private static func openUDF(_ reader: Reader) async throws -> Lister? {
        guard let anchor = try await reader.read(256 * sector, sector), anchor.u16(0) == 2 else { return nil }
        var partition: Int64?, fileSet: Int64?
        let first = anchor.u32(20)
        for number in first..<(first + min(64, anchor.u32(16) / sector)) {
            guard let descriptor = try await reader.read(number * sector, sector) else { break }
            switch descriptor.u16(0) {
            case 5: partition = descriptor.u32(188)
            case 6 where descriptor.u32(212) == sector: fileSet = descriptor.u32(248 + 4)
            case 8: break
            default: continue
            }
            if descriptor.u16(0) == 8 { break }
        }
        guard let partition, let fileSet,
              let set = try await reader.read((partition + fileSet) * sector, sector), set.u16(0) == 256 else { return nil }
        let root = set.u32(400 + 4)

        return { folder in
            // A folder from this file system has one extent: where its file entry is.
            let entry = folder?.extents.first?.offset ?? (partition + root) * sector
            let (data, extents) = try await readFileEntry(reader, at: entry, partition: partition)
            var entries: [Entry] = []
            for item in parseUDFFolder(try await data.asyncOr { try await reader.read(extents) }) {
                let location = (partition + item.block) * sector
                if item.isDirectory {
                    entries.append(Entry(name: item.name, isDirectory: true, extents: [Extent(offset: location, length: sector)]))
                } else {
                    let file = try await readFileEntry(reader, at: location, partition: partition)
                    entries.append(Entry(name: item.name, isDirectory: false, extents: file.extents))
                }
            }
            return entries
        }
    }

    /// Returns the contents if they are stored in the entry itself, or else where they are.
    private static func readFileEntry(_ reader: Reader, at offset: Int64, partition: Int64) async throws
        -> (data: Bytes?, extents: [Extent]) {
        guard let entry = try await reader.read(offset, sector) else { return (nil, []) }
        let header: Int // Size before the extended attributes
        switch entry.u16(0) {
        case 261: header = 176
        case 266: header = 216
        default: return (nil, [])
        }
        let start = header + Int(entry.u32(header - 8)), size = Int(entry.u32(header - 4))
        var rest = entry.u32(56) | entry.u32(60) << 32
        let kind = entry.u16(34) & 7
        if kind == 3 { return (Bytes(data: entry.slice(start, Int(min(rest, sector)))), []) }

        let step = kind == 0 ? 8 : 16 // Short or long allocation descriptors
        var extents: [Extent] = []
        for position in stride(from: start, to: min(start + size, 2048), by: step) where rest > 0 {
            let length = min(rest, entry.u32(position) & 0x3FFF_FFFF)
            guard length > 0 else { break }
            extents.append(Extent(offset: (partition + entry.u32(position + 4)) * sector, length: length))
            rest -= length
        }
        return (nil, extents)
    }

    private static func parseUDFFolder(_ data: Bytes) -> [(name: String, isDirectory: Bool, block: Int64)] {
        var result: [(String, Bool, Int64)] = []
        var position = 0
        while position + 38 <= data.data.count, data.u16(position) == 257 {
            let flags = data.u8(position + 18), nameSize = data.u8(position + 19)
            let nameStart = position + 38 + data.u16(position + 36)
            if flags & 0x0C == 0 { // Neither deleted nor the parent
                let bytes = data.slice(nameStart, nameSize)
                let text = bytes.dropFirst()
                let name = bytes.first == 16
                    ? String(decoding: stride(from: 1, to: bytes.count - 1, by: 2).map {
                        UInt16(bytes[$0]) << 8 | UInt16(bytes[$0 + 1]) }, as: UTF16.self)
                    : String(String.UnicodeScalarView(text.map { UnicodeScalar($0) }))
                result.append((name, flags & 2 != 0, data.u32(position + 24)))
            }
            position = (nameStart + nameSize + 3) / 4 * 4
        }
        return result
    }
}

private extension Optional {
    func asyncOr(_ other: () async throws -> Wrapped) async rethrows -> Wrapped {
        if let self { return self }
        return try await other()
    }
}

public enum ISOImageError: Error, Equatable {
    case noDVD
    case fileNotFound(String)
}
