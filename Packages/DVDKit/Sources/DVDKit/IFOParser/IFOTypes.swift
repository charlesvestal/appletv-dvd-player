import Foundation

// MARK: - DVD Time

/// DVD BCD-encoded time with frame rate.
public struct DVDTime: Sendable, Equatable {
    public let hours: UInt8
    public let minutes: UInt8
    public let seconds: UInt8
    public let frames: UInt8
    public let frameRate: FrameRate

    public enum FrameRate: UInt8, Sendable, Equatable {
        case fps25 = 1   // PAL
        case fps30 = 3   // NTSC (29.97 drop-frame)
    }

    public var totalSeconds: Double {
        let h = Double(hours)
        let m = Double(minutes)
        let s = Double(seconds)
        let f = Double(frames)
        let fps: Double = frameRate == .fps25 ? 25.0 : 29.97
        return h * 3600 + m * 60 + s + f / fps
    }

    /// Parse from 4 bytes of BCD-encoded DVD time.
    public init(from reader: inout IFOReader) throws {
        let b0 = try reader.readUInt8()
        let b1 = try reader.readUInt8()
        let b2 = try reader.readUInt8()
        let b3 = try reader.readUInt8()

        hours = DVDTime.bcd(b0)
        minutes = DVDTime.bcd(b1)
        seconds = DVDTime.bcd(b2)
        frames = DVDTime.bcd(b3 & 0x3F)
        frameRate = FrameRate(rawValue: (b3 >> 6) & 0x03) ?? .fps30
    }

    public init(hours: UInt8, minutes: UInt8, seconds: UInt8, frames: UInt8, frameRate: FrameRate) {
        self.hours = hours
        self.minutes = minutes
        self.seconds = seconds
        self.frames = frames
        self.frameRate = frameRate
    }

    private static func bcd(_ byte: UInt8) -> UInt8 {
        (byte >> 4) * 10 + (byte & 0x0F)
    }
}

// MARK: - Video Attributes

public struct VideoAttributes: Sendable, Equatable {
    public let codingMode: CodingMode
    public let standard: VideoStandard
    public let aspectRatio: AspectRatio
    public let allowedDisplayMode: DisplayMode
    public let lineResolution: LineResolution

    public enum CodingMode: UInt8, Sendable, Equatable {
        case mpeg1 = 0
        case mpeg2 = 1
    }

    public enum VideoStandard: UInt8, Sendable, Equatable {
        case ntsc = 0
        case pal = 1
    }

    public enum AspectRatio: UInt8, Sendable, Equatable {
        case fourByThree = 0
        case sixteenByNine = 3
    }

    public enum DisplayMode: UInt8, Sendable, Equatable {
        case normal = 0
        case panScan = 1
        case letterbox = 2
        case both = 3
    }

    public enum LineResolution: Sendable, Equatable {
        case ntsc720x480
        case ntsc704x480
        case ntsc352x480
        case ntsc352x240
        case pal720x576
        case pal704x576
        case pal352x576
        case pal352x288
    }

    public init(from reader: inout IFOReader) throws {
        let b0 = try reader.readUInt8()
        let b1 = try reader.readUInt8()

        codingMode = CodingMode(rawValue: (b0 >> 6) & 0x03) ?? .mpeg2
        standard = VideoStandard(rawValue: (b0 >> 4) & 0x01) ?? .ntsc
        aspectRatio = AspectRatio(rawValue: (b0 >> 2) & 0x03) ?? .fourByThree
        allowedDisplayMode = DisplayMode(rawValue: b0 & 0x03) ?? .normal

        let res = (b1 >> 3) & 0x07
        if standard == .ntsc {
            switch res {
            case 0: lineResolution = .ntsc720x480
            case 1: lineResolution = .ntsc704x480
            case 2: lineResolution = .ntsc352x480
            case 3: lineResolution = .ntsc352x240
            default: lineResolution = .ntsc720x480
            }
        } else {
            switch res {
            case 0: lineResolution = .pal720x576
            case 1: lineResolution = .pal704x576
            case 2: lineResolution = .pal352x576
            case 3: lineResolution = .pal352x288
            default: lineResolution = .pal720x576
            }
        }
    }

    public init(
        codingMode: CodingMode, standard: VideoStandard, aspectRatio: AspectRatio,
        allowedDisplayMode: DisplayMode, lineResolution: LineResolution
    ) {
        self.codingMode = codingMode
        self.standard = standard
        self.aspectRatio = aspectRatio
        self.allowedDisplayMode = allowedDisplayMode
        self.lineResolution = lineResolution
    }
}

// MARK: - Audio Attributes

public struct AudioAttributes: Sendable, Equatable {
    public let codingMode: AudioCodingMode
    public let channels: UInt8
    public let sampleRate: UInt32
    public let languageCode: String
    /// Kind of track. 3 and 4 are commentary, 2 is for the visually impaired.
    public let codeExtension: UInt8

    public enum AudioCodingMode: UInt8, Sendable, Equatable {
        case ac3 = 0
        case mpeg1 = 2
        case mpeg2ext = 3
        case lpcm = 4
        case dts = 6
    }

    public init(from reader: inout IFOReader) throws {
        let b0 = try reader.readUInt8()
        codingMode = AudioCodingMode(rawValue: (b0 >> 5) & 0x07) ?? .ac3
        let multichannel = (b0 >> 4) & 0x01
        _ = multichannel // reserved for future use

        let b1 = try reader.readUInt8()
        sampleRate = (b1 >> 4) & 0x03 == 0 ? 48000 : 96000

        // Language code: 2 bytes, ISO 639
        let langData = try reader.readBytes(2)
        if langData[langData.startIndex] != 0 {
            languageCode = String(data: langData, encoding: .ascii) ?? "  "
        } else {
            languageCode = "  "
        }

        try reader.skip(1) // language extension
        codeExtension = try reader.readUInt8()
        try reader.skip(2)

        channels = (b1 & 0x07) + 1
    }

    public init(codingMode: AudioCodingMode, channels: UInt8, sampleRate: UInt32, languageCode: String,
                codeExtension: UInt8 = 0) {
        self.codeExtension = codeExtension
        self.codingMode = codingMode
        self.channels = channels
        self.sampleRate = sampleRate
        self.languageCode = languageCode
    }
}

// MARK: - Subpicture Attributes

public struct SubpictureAttributes: Sendable, Equatable {
    public let codingMode: SubpictureCodingMode
    public let languageCode: String
    /// Kind of subtitles. 5 to 7 are captions, 9 is forced, 13 to 15 are commentary.
    public let codeExtension: UInt8

    public enum SubpictureCodingMode: UInt8, Sendable, Equatable {
        case rle = 0
    }

    public init(from reader: inout IFOReader) throws {
        let b0 = try reader.readUInt8()
        codingMode = SubpictureCodingMode(rawValue: (b0 >> 5) & 0x07) ?? .rle

        try reader.skip(1) // reserved

        // Language code
        let langData = try reader.readBytes(2)
        if langData[langData.startIndex] != 0 {
            languageCode = String(data: langData, encoding: .ascii) ?? "  "
        } else {
            languageCode = "  "
        }

        try reader.skip(1) // language extension
        codeExtension = try reader.readUInt8()
    }

    public init(codingMode: SubpictureCodingMode, languageCode: String, codeExtension: UInt8 = 0) {
        self.codeExtension = codeExtension
        self.codingMode = codingMode
        self.languageCode = languageCode
    }
}

// MARK: - DVD Command

/// Raw 8-byte DVD command (decoded in Phase 2 by DVDVM).
public struct DVDCommand: Sendable, Equatable {
    public let bytes: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)

    public init(from reader: inout IFOReader) throws {
        let data = try reader.readBytes(8)
        let base = data.startIndex
        bytes = (data[base], data[base+1], data[base+2], data[base+3],
                 data[base+4], data[base+5], data[base+6], data[base+7])
    }

    public init(bytes: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)) {
        self.bytes = bytes
    }

    public static func == (lhs: DVDCommand, rhs: DVDCommand) -> Bool {
        lhs.bytes.0 == rhs.bytes.0 && lhs.bytes.1 == rhs.bytes.1 &&
        lhs.bytes.2 == rhs.bytes.2 && lhs.bytes.3 == rhs.bytes.3 &&
        lhs.bytes.4 == rhs.bytes.4 && lhs.bytes.5 == rhs.bytes.5 &&
        lhs.bytes.6 == rhs.bytes.6 && lhs.bytes.7 == rhs.bytes.7
    }
}

// MARK: - Cell Playback

public struct CellPlayback: Sendable, Equatable {
    /// Position of the cell in its block.
    public let blockMode: BlockMode
    public let blockType: BlockType
    public let seamlessPlayback: Bool
    public let interleaved: Bool
    public let stcDiscontinuity: Bool
    public let seamlessAngle: Bool
    public let playbackTime: DVDTime
    public let firstVOBUStartSector: UInt32
    public let firstILVUEndSector: UInt32
    public let lastVOBUStartSector: UInt32
    public let lastVOBUEndSector: UInt32
    /// Seconds to hold the last picture. 255 means until the user acts.
    public let stillTime: UInt8
    /// Cell command to run at the end of the cell, starting at 1. 0 means none.
    public let commandNumber: UInt8

    public enum BlockMode: UInt8, Sendable, Equatable {
        case notInBlock = 0
        case firstCell = 1
        case middleCell = 2
        case lastCell = 3
    }

    public enum BlockType: UInt8, Sendable, Equatable {
        case none = 0
        case angle = 1
    }

    public init(from reader: inout IFOReader) throws {
        let flags1 = try reader.readUInt8()
        try reader.skip(1) // playback mode and restrictions

        blockMode = BlockMode(rawValue: (flags1 >> 6) & 0x03) ?? .notInBlock
        blockType = BlockType(rawValue: (flags1 >> 4) & 0x03) ?? .none
        seamlessPlayback = (flags1 & 0x08) != 0
        interleaved = (flags1 & 0x04) != 0
        stcDiscontinuity = (flags1 & 0x02) != 0
        seamlessAngle = (flags1 & 0x01) != 0

        stillTime = try reader.readUInt8()
        commandNumber = try reader.readUInt8()

        playbackTime = try DVDTime(from: &reader)

        firstVOBUStartSector = try reader.readUInt32()
        firstILVUEndSector = try reader.readUInt32()
        lastVOBUStartSector = try reader.readUInt32()
        lastVOBUEndSector = try reader.readUInt32()
    }

    public init(
        blockMode: BlockMode, blockType: BlockType,
        seamlessPlayback: Bool, interleaved: Bool,
        stcDiscontinuity: Bool, seamlessAngle: Bool,
        playbackTime: DVDTime,
        firstVOBUStartSector: UInt32, firstILVUEndSector: UInt32,
        lastVOBUStartSector: UInt32, lastVOBUEndSector: UInt32,
        stillTime: UInt8 = 0, commandNumber: UInt8 = 0
    ) {
        self.blockMode = blockMode
        self.blockType = blockType
        self.stillTime = stillTime
        self.commandNumber = commandNumber
        self.seamlessPlayback = seamlessPlayback
        self.interleaved = interleaved
        self.stcDiscontinuity = stcDiscontinuity
        self.seamlessAngle = seamlessAngle
        self.playbackTime = playbackTime
        self.firstVOBUStartSector = firstVOBUStartSector
        self.firstILVUEndSector = firstILVUEndSector
        self.lastVOBUStartSector = lastVOBUStartSector
        self.lastVOBUEndSector = lastVOBUEndSector
    }
}

// MARK: - Program Chain (PGC)

public struct ProgramChain: Sendable, Equatable {
    public let numberOfPrograms: UInt8
    public let numberOfCells: UInt8
    public let preCommands: [DVDCommand]
    public let postCommands: [DVDCommand]
    public let cellCommands: [DVDCommand]
    public let programMap: [UInt8]
    public let cellPlaybackTable: [CellPlayback]
    public let playbackTime: DVDTime
    public let audioStreamControl: [UInt16]
    public let subpictureStreamControl: [UInt32]
    public let nextPGCNumber: UInt16
    public let previousPGCNumber: UInt16
    public let goUpPGCNumber: UInt16
    public let stillTime: UInt8
    public let pgPlaybackMode: UInt8
    public let palette: [UInt32]

    /// Size of a PGC header (fixed portion before variable tables).
    static let headerSize = 236 // 0xEC bytes

    /// Parse a PGC from the DVD spec layout:
    /// 0x00: zero_1 (2), 0x02: nr_of_programs (1), 0x03: nr_of_cells (1),
    /// 0x04: playback_time (4), 0x08: prohibited_ops (4),
    /// 0x0C: audio_control[8] (16), 0x1C: subp_control[32] (128),
    /// 0x9C: next_pgc_nr (2), 0x9E: prev_pgc_nr (2), 0xA0: goup_pgc_nr (2),
    /// 0xA2: still_time (1), 0xA3: pg_playback_mode (1),
    /// 0xA4: palette[16] (64),
    /// 0xE4: command_tbl_offset (2), 0xE6: program_map_offset (2),
    /// 0xE8: cell_playback_offset (2), 0xEA: cell_position_offset (2)
    public init(from reader: inout IFOReader, baseOffset: Int) throws {
        try reader.seek(to: baseOffset)

        // 0x00: reserved (2 bytes)
        try reader.skip(2)

        // 0x02: nr_of_programs (1), nr_of_cells (1)
        numberOfPrograms = try reader.readUInt8()
        numberOfCells = try reader.readUInt8()

        // 0x04: playback_time (4 bytes)
        playbackTime = try DVDTime(from: &reader)

        // 0x08: prohibited user ops (4 bytes)
        try reader.skip(4)

        // 0x0C: audio stream control (8 entries, 2 bytes each = 16 bytes)
        var asc: [UInt16] = []
        for _ in 0..<8 {
            asc.append(try reader.readUInt16())
        }
        audioStreamControl = asc

        // 0x1C: subpicture stream control (32 entries, 4 bytes each = 128 bytes)
        var ssc: [UInt32] = []
        for _ in 0..<32 {
            ssc.append(try reader.readUInt32())
        }
        subpictureStreamControl = ssc

        // 0x9C: next/prev/goUp PGC numbers
        nextPGCNumber = try reader.readUInt16()
        previousPGCNumber = try reader.readUInt16()
        goUpPGCNumber = try reader.readUInt16()

        // 0xA2: still_time, pg_playback_mode
        stillTime = try reader.readUInt8()
        pgPlaybackMode = try reader.readUInt8()

        // 0xA4: palette (16 entries, 4 bytes each = 64 bytes)
        var pal: [UInt32] = []
        for _ in 0..<16 {
            pal.append(try reader.readUInt32())
        }
        palette = pal

        // 0xE4: table offsets (relative to PGC start)
        let commandTableOffset = try reader.readUInt16()
        let programMapOffset = try reader.readUInt16()
        let cellPlaybackOffset = try reader.readUInt16()
        _ = try reader.readUInt16() // cell position table offset

        // Parse program map
        var pmap: [UInt8] = []
        if programMapOffset != 0 {
            try reader.seek(to: baseOffset + Int(programMapOffset))
            let programCount = Int(numberOfPrograms)
            for _ in 0..<programCount {
                pmap.append(try reader.readUInt8())
            }
        }
        programMap = pmap

        // Parse cell playback table
        var cells: [CellPlayback] = []
        if cellPlaybackOffset != 0 {
            try reader.seek(to: baseOffset + Int(cellPlaybackOffset))
            let cellCount = Int(numberOfCells)
            for _ in 0..<cellCount {
                cells.append(try CellPlayback(from: &reader))
            }
        }
        cellPlaybackTable = cells

        // Parse command table
        var pre: [DVDCommand] = []
        var post: [DVDCommand] = []
        var cell: [DVDCommand] = []
        if commandTableOffset != 0 {
            try reader.seek(to: baseOffset + Int(commandTableOffset))
            let preCount = Int(try reader.readUInt16())
            let postCount = Int(try reader.readUInt16())
            let cellCmdCount = Int(try reader.readUInt16())
            try reader.skip(2) // end address (relative)

            for _ in 0..<preCount { pre.append(try DVDCommand(from: &reader)) }
            for _ in 0..<postCount { post.append(try DVDCommand(from: &reader)) }
            for _ in 0..<cellCmdCount { cell.append(try DVDCommand(from: &reader)) }
        }
        preCommands = pre
        postCommands = post
        cellCommands = cell
    }

    public init(
        numberOfPrograms: UInt8 = 0, numberOfCells: UInt8 = 0,
        preCommands: [DVDCommand], postCommands: [DVDCommand], cellCommands: [DVDCommand],
        programMap: [UInt8], cellPlaybackTable: [CellPlayback],
        playbackTime: DVDTime, audioStreamControl: [UInt16],
        subpictureStreamControl: [UInt32],
        nextPGCNumber: UInt16, previousPGCNumber: UInt16, goUpPGCNumber: UInt16,
        stillTime: UInt8, pgPlaybackMode: UInt8, palette: [UInt32]
    ) {
        self.numberOfPrograms = numberOfPrograms
        self.numberOfCells = numberOfCells
        self.preCommands = preCommands
        self.postCommands = postCommands
        self.cellCommands = cellCommands
        self.programMap = programMap
        self.cellPlaybackTable = cellPlaybackTable
        self.playbackTime = playbackTime
        self.audioStreamControl = audioStreamControl
        self.subpictureStreamControl = subpictureStreamControl
        self.nextPGCNumber = nextPGCNumber
        self.previousPGCNumber = previousPGCNumber
        self.goUpPGCNumber = goUpPGCNumber
        self.stillTime = stillTime
        self.pgPlaybackMode = pgPlaybackMode
        self.palette = palette
    }
}

// MARK: - Title Search Pointer

/// Maps a title number to a VTS number, VTS title number, and start PGC number.
public struct TitleSearchPointer: Sendable, Equatable {
    public let titlePlaybackType: UInt8
    public let numberOfAngles: UInt8
    public let numberOfChapters: UInt16
    public let parentalManagementMask: UInt16
    public let vtsNumber: UInt8
    public let vtsTitleNumber: UInt8
    public let startSector: UInt32

    /// Each TT_SRPT entry is 12 bytes.
    public init(from reader: inout IFOReader) throws {
        titlePlaybackType = try reader.readUInt8()
        numberOfAngles = try reader.readUInt8()
        numberOfChapters = try reader.readUInt16()
        parentalManagementMask = try reader.readUInt16()
        vtsNumber = try reader.readUInt8()
        vtsTitleNumber = try reader.readUInt8()
        startSector = try reader.readUInt32()
    }

    public init(
        titlePlaybackType: UInt8, numberOfAngles: UInt8, numberOfChapters: UInt16,
        parentalManagementMask: UInt16, vtsNumber: UInt8, vtsTitleNumber: UInt8,
        startSector: UInt32
    ) {
        self.titlePlaybackType = titlePlaybackType
        self.numberOfAngles = numberOfAngles
        self.numberOfChapters = numberOfChapters
        self.parentalManagementMask = parentalManagementMask
        self.vtsNumber = vtsNumber
        self.vtsTitleNumber = vtsTitleNumber
        self.startSector = startSector
    }
}

// MARK: - Part of Title Search Pointer

/// Maps chapter (PTT) numbers within a VTS title to PGC number and program number.
public struct PartOfTitle: Sendable, Equatable {
    public let pgcNumber: UInt16
    public let programNumber: UInt16

    public init(from reader: inout IFOReader) throws {
        pgcNumber = try reader.readUInt16()
        programNumber = try reader.readUInt16()
    }

    public init(pgcNumber: UInt16, programNumber: UInt16) {
        self.pgcNumber = pgcNumber
        self.programNumber = programNumber
    }
}

// MARK: - Cell Address

public struct CellAddress: Sendable, Equatable {
    public let vobID: UInt16
    public let cellID: UInt8
    public let startSector: UInt32
    public let lastSector: UInt32

    public init(from reader: inout IFOReader) throws {
        vobID = try reader.readUInt16()
        cellID = try reader.readUInt8()
        try reader.skip(1) // padding
        startSector = try reader.readUInt32()
        lastSector = try reader.readUInt32()
    }

    public init(vobID: UInt16, cellID: UInt8, startSector: UInt32, lastSector: UInt32) {
        self.vobID = vobID
        self.cellID = cellID
        self.startSector = startSector
        self.lastSector = lastSector
    }
}
