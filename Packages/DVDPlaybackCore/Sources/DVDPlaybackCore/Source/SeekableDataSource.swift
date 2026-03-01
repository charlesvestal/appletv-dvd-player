import Foundation

public protocol SeekableDataSource: Sendable {
    func read(offset: Int64, length: Int) async throws -> Data
    func fileSize() async throws -> Int64
}
