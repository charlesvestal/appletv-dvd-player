import Foundation

public struct ISODataSource: Sendable {
    public static let sectorSize = 2048
    private let reader: SeekableDataSource

    public init(reader: SeekableDataSource) {
        self.reader = reader
    }

    public func readSector(_ lba: Int64) async throws -> Data {
        try await reader.read(offset: lba * Int64(Self.sectorSize), length: Self.sectorSize)
    }

    public func readSectors(offset lba: Int64, count: Int) async throws -> Data {
        try await reader.read(offset: lba * Int64(Self.sectorSize), length: count * Self.sectorSize)
    }
}
