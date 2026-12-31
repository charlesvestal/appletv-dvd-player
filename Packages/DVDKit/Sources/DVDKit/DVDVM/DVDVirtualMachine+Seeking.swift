import Foundation

/// A place in a film, to continue there another day.
public struct DVDBookmark: Codable, Sendable, Equatable {
    var vtsIndex: Int
    var pgcIndex: Int
    var cellIndex: Int
    var sector: UInt32
    var gprm: [UInt16]
    var sprm: [UInt16]
}

extension DVDVirtualMachine {
    /// Where the VOBU being read is in the program chain, and how long that chain is, in seconds.
    /// Nil in menus.
    public var titlePosition: (elapsed: Double, duration: Double)? {
        guard domain == .title, let nav = currentNav, nav.highlights == nil else { return nil }
        let start = cellStarts[blockStart(of: currentCellIndex)]
        return (start + nav.cellElapsed, titleDuration)
    }

    /// Seconds at which each chapter starts.
    public var chapterStarts: [Double] {
        let starts = cellStarts
        return currentPGC.programMap.map { Int($0) - 1 }.filter(starts.indices.contains).map { starts[$0] }
    }

    private var titleDuration: Double {
        let cells = currentPGC.cellPlaybackTable
        return zip(cells.indices, cells).reduce(0) { $0 + (blockStart(of: $1.0) == $1.0 ? $1.1.playbackTime.totalSeconds : 0) }
    }

    /// Start time of each cell. The angles of a block play instead of each other, so they share one.
    private var cellStarts: [Double] {
        var time = 0.0
        var starts: [Double] = []
        for (index, cell) in currentPGC.cellPlaybackTable.enumerated() {
            let first = blockStart(of: index)
            starts.append(first == index ? time : starts[first])
            if first == index { time += cell.playbackTime.totalSeconds }
        }
        return starts
    }

    private func blockStart(of index: Int) -> Int {
        let cells = currentPGC.cellPlaybackTable
        guard cells[index].blockType == .angle else { return index }
        return cells[...index].lastIndex { $0.blockMode == .firstCell } ?? index
    }

    /// The cell that plays at a time, and the time from its start.
    public func cell(at time: Double) -> (index: Int, elapsed: Double)? {
        guard domain == .title, !currentPGC.cellPlaybackTable.isEmpty else { return nil }
        let starts = cellStarts
        let index = starts.indices.last { blockStart(of: $0) == $0 && starts[$0] <= max(0, time) } ?? 0
        let cells = currentPGC.cellPlaybackTable
        let angle = index + registers.angle - 1
        let isAngle = registers.angle > 1 && cells.indices.contains(angle) && blockStart(of: angle) == index
        return (isAngle ? angle : index, max(0, time) - starts[index])
    }

    public var bookmark: DVDBookmark? {
        guard titlePosition != nil, let vts = currentVTSIndex, let sector = currentVOBUStart else { return nil }
        return DVDBookmark(vtsIndex: vts, pgcIndex: currentPGCIndex, cellIndex: currentCellIndex, sector: sector,
                           gprm: registers.gprm, sprm: registers.sprm)
    }
}
