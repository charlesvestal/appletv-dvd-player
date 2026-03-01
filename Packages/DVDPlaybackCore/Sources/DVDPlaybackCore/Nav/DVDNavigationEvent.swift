import Foundation

public enum DVDNavRawEvent: Int32 {
    case blockOK = 0, nop = 1, stillFrame = 2
    case spuStreamChange = 3, audioStreamChange = 4
    case vtsChange = 5, cellChange = 6, navPacket = 7
    case stop = 8, highlight = 9, spuClutChange = 10
    case hopChannel = 12, wait = 13
}

public enum DVDNavigationEvent: Equatable {
    case block
    case nop
    case stillFrame(seconds: Int)
    case spuStreamChange
    case audioStreamChange
    case vtsChange
    case cellChange
    case navPacket
    case stop
    case highlight
    case spuClutChange
    case hopChannel
    case wait

    public static func from(rawEvent: Int32, length: Int32) -> DVDNavigationEvent {
        switch DVDNavRawEvent(rawValue: rawEvent) {
        case .blockOK: return .block
        case .nop: return .nop
        case .stillFrame: return .stillFrame(seconds: Int(length))
        case .spuStreamChange: return .spuStreamChange
        case .audioStreamChange: return .audioStreamChange
        case .vtsChange: return .vtsChange
        case .cellChange: return .cellChange
        case .navPacket: return .navPacket
        case .stop: return .stop
        case .highlight: return .highlight
        case .spuClutChange: return .spuClutChange
        case .hopChannel: return .hopChannel
        case .wait: return .wait
        case .none: return .nop
        }
    }
}
