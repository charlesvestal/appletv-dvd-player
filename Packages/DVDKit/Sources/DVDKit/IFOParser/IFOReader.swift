import Foundation

/// Errors thrown by `IFOReader`.
public enum IFOReaderError: Error, Equatable {
    case outOfBounds(needed: Int, available: Int)
    case seekOutOfRange(offset: Int, size: Int)
}

/// Cursor-based big-endian binary reader over `Data`.
///
/// DVD IFO files are big-endian. This reader provides sequential access
/// with explicit seek support for navigating to sector-based offsets.
public struct IFOReader: Sendable {
    public let data: Data
    public private(set) var position: Int

    public var remaining: Int { data.count - position }
    public var isAtEnd: Bool { position >= data.count }

    public init(data: Data) {
        self.data = data
        self.position = 0
    }

    // MARK: - Sequential reads

    public mutating func readUInt8() throws -> UInt8 {
        try ensureAvailable(1)
        let value = data[data.startIndex + position]
        position += 1
        return value
    }

    public mutating func readUInt16() throws -> UInt16 {
        try ensureAvailable(2)
        let offset = data.startIndex + position
        let value = UInt16(data[offset]) << 8 | UInt16(data[offset + 1])
        position += 2
        return value
    }

    public mutating func readUInt32() throws -> UInt32 {
        try ensureAvailable(4)
        let offset = data.startIndex + position
        let value = UInt32(data[offset]) << 24
            | UInt32(data[offset + 1]) << 16
            | UInt32(data[offset + 2]) << 8
            | UInt32(data[offset + 3])
        position += 4
        return value
    }

    public mutating func readBytes(_ count: Int) throws -> Data {
        try ensureAvailable(count)
        let start = data.startIndex + position
        let result = data[start ..< start + count]
        position += count
        return result
    }

    // MARK: - Navigation

    public mutating func skip(_ count: Int) throws {
        try ensureAvailable(count)
        position += count
    }

    public mutating func seek(to offset: Int) throws {
        guard offset >= 0 && offset <= data.count else {
            throw IFOReaderError.seekOutOfRange(offset: offset, size: data.count)
        }
        position = offset
    }

    /// Seek to a sector-based offset (each sector = 2048 bytes).
    public mutating func seekToSector(_ sector: UInt32) throws {
        let byteOffset = Int(sector) * 2048
        try seek(to: byteOffset)
    }

    // MARK: - Private

    private func ensureAvailable(_ count: Int) throws {
        guard remaining >= count else {
            throw IFOReaderError.outOfBounds(needed: count, available: remaining)
        }
    }
}
