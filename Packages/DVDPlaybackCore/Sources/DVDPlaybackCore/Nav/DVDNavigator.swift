import Foundation

public enum DVDRemoteCommand: Equatable, Sendable {
    case up, down, left, right, select, menu

    public var dvdnavAction: String {
        switch self {
        case .up: return "upper_button_select"
        case .down: return "lower_button_select"
        case .left: return "left_button_select"
        case .right: return "right_button_select"
        case .select: return "button_activate"
        case .menu: return "menu_call"
        }
    }
}

public protocol DVDNavigatorProtocol: Sendable {
    func send(_ command: DVDRemoteCommand) async throws
    func setAngle(_ angle: Int) async throws
    func getAngleInfo() async throws -> (current: Int, total: Int)
    func nextEvent() async throws -> DVDNavigationEvent
}

/// Extended protocol for navigators that provide block data and still/wait skip support.
public protocol PlaybackNavigatorProtocol: DVDNavigatorProtocol {
    func lastBlockData() -> Data
    func stillSkip() async throws
    func waitSkip() async throws
    var isInMenu: Bool { get }
    /// Substream ID of the audio track to play, or nil for none.
    var audioStreamID: UInt8? { get }
}
