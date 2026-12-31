import DVDKit
import Foundation

public enum DVDRemoteCommand: Equatable, Sendable {
    case up, down, left, right, select
    /// Open the disc's menu, or return to the film if it is open.
    case menu
    /// Return from a menu to the film.
    case resume
    case nextChapter, previousChapter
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
    var subpictureStream: SubpictureStream? { get }
    /// Buttons at the place being read, and the highlighted one starting at 1.
    var menuState: (highlights: ButtonHighlights, selected: Int)? { get }
}

public struct SubpictureStream: Sendable, Equatable {
    /// Substream ID, from 0x20.
    public var id: UInt8
    public var palette: [UInt32]
    /// False to show only subpictures that the disc forces.
    public var showsAll: Bool
}
