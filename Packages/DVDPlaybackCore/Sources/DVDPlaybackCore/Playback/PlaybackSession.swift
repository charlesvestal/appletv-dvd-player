import Foundation

public final class PlaybackSession: @unchecked Sendable {
    private let navigator: any DVDNavigatorProtocol
    private let decoder: any DVDDecoderProtocol
    private let audioOutput: any AudioOutputProtocol

    public init(navigator: any DVDNavigatorProtocol, decoder: any DVDDecoderProtocol,
                audioOutput: any AudioOutputProtocol) {
        self.navigator = navigator
        self.decoder = decoder
        self.audioOutput = audioOutput
    }

    public func handleRemoteCommand(_ command: DVDRemoteCommand) async throws {
        try await navigator.send(command)
    }

    public func switchAngle(to angle: Int) async throws {
        try await navigator.setAngle(angle)
    }

    public func getAngleInfo() async throws -> (current: Int, total: Int) {
        try await navigator.getAngleInfo()
    }
}
