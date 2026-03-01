import Foundation
@preconcurrency import AMSMB2

/// Creates a connected SMB client for the given server and share.
public enum SMBClientFactory {
    public static func createClient(
        host: String,
        share: String,
        username: String = "guest",
        password: String = ""
    ) async throws -> SMBClientProtocol {
        let url = URL(string: "smb://\(host)")!
        let credential = URLCredential(user: username, password: password, persistence: .forSession)
        let manager = SMB2Manager(url: url, credential: credential)!
        try await manager.connectShare(name: share)
        return manager
    }
}
