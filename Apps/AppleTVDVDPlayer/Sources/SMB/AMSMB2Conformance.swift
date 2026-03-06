import Foundation
@preconcurrency import AMSMB2

extension SMB2Manager: SMBClientProtocol {
    public func contents(atPath path: String, range: Range<UInt64>?) async throws -> Data {
        try await contents(atPath: path, range: range, progress: nil)
    }

    public func contentsOfDirectory(atPath path: String) async throws -> [[URLResourceKey: Any]] {
        try await contentsOfDirectory(atPath: path, recursive: false)
    }
}
