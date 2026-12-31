import Testing
@testable import DVDKit
import Foundation

/// DVDFileProvider that reads from a VIDEO_TS folder on the local filesystem.
struct LocalFolderProvider: DVDFileProvider, @unchecked Sendable {
    let folderURL: URL

    func readFile(name: String, offset: UInt64, length: Int) async throws -> Data {
        let fileURL = folderURL.appendingPathComponent(name)
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { handle.closeFile() }
        handle.seek(toFileOffset: offset)
        let data = handle.readData(ofLength: length)
        return data
    }

    func fileSize(name: String) async throws -> UInt64 {
        let fileURL = folderURL.appendingPathComponent(name)
        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        return (attrs[.size] as? UInt64) ?? 0
    }

    func listFiles() async throws -> [DVDFileEntry] {
        let contents = try FileManager.default.contentsOfDirectory(atPath: folderURL.path)
        return try contents.map { name in
            let fileURL = folderURL.appendingPathComponent(name)
            let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
            let size = (attrs[.size] as? UInt64) ?? 0
            return DVDFileEntry(name: name, size: size)
        }
    }

    // Synchronous convenience for direct parsing tests
    func readFileSync(name: String) throws -> Data {
        let fileURL = folderURL.appendingPathComponent(name)
        return try Data(contentsOf: fileURL)
    }
}

// MARK: - Helpers

private let sampleOutputBase = URL(
    fileURLWithPath: "/Volumes/ExtFS/charlesvestal/github/appletv-dvd-player/sample-generator/output"
)

private func provider(for disc: String) -> LocalFolderProvider {
    LocalFolderProvider(folderURL: sampleOutputBase
        .appendingPathComponent(disc)
        .appendingPathComponent("VIDEO_TS"))
}

private func discExists(_ disc: String) -> Bool {
    FileManager.default.fileExists(atPath: sampleOutputBase
        .appendingPathComponent(disc)
        .appendingPathComponent("VIDEO_TS/VIDEO_TS.IFO").path)
}

// MARK: - Disc 01: Minimal single title

@Suite("Real Disc 01 — Minimal Single Title")
struct Disc01Tests {
    let disc = "disc_01_minimal_single_title"

    @Test("VMG parses successfully")
    func vmgParses() throws {
        try XCTSkipUnless(discExists(disc))
        let p = provider(for: disc)
        let data = try p.readFileSync(name: "VIDEO_TS.IFO")
        let vmg = try VMGParser.parse(data: data)

        #expect(vmg.numberOfVTS == 1)
        #expect(vmg.titleSearchPointers.count == 1)
        #expect(vmg.titleSearchPointers[0].vtsNumber == 1)
    }

    @Test("VTS_01 parses successfully")
    func vtsParses() throws {
        try XCTSkipUnless(discExists(disc))
        let p = provider(for: disc)
        let data = try p.readFileSync(name: "VTS_01_0.IFO")
        let vts = try VTSParser.parse(data: data, vtsNumber: 1)

        #expect(vts.pgcInfoTable.count >= 1)
        #expect(vts.pgcInfoTable[0].cellPlaybackTable.count >= 1)
        #expect(vts.videoAttributes.standard == .ntsc)
    }

    @Test("Full disc loads via DVDDiscLoader")
    func discLoads() async throws {
        try XCTSkipUnless(discExists(disc))
        let info = try await DVDDiscLoader.load(provider: provider(for: disc))
        #expect(info.titleCount == 1)
        let lookup = info.lookupTitle(1)
        #expect(lookup != nil)
    }
}

// MARK: - Disc 02: VMG menu with button

@Suite("Real Disc 02 — VMG Menu Button")
struct Disc02Tests {
    let disc = "disc_02_vmg_menu_button"

    @Test("VMG parses and has title")
    func vmgParses() throws {
        try XCTSkipUnless(discExists(disc))
        let data = try provider(for: disc).readFileSync(name: "VIDEO_TS.IFO")
        let vmg = try VMGParser.parse(data: data)

        #expect(vmg.numberOfVTS == 1)
        #expect(vmg.titleSearchPointers.count == 1)
        // dvdauthor FP_PGC has a pre command (JumpSS to VMGM menu)
        #expect(vmg.firstPlayPGC.preCommands.count >= 1)
    }

    @Test("VTS title PGC parses with cells")
    func vtsParsesWithCells() throws {
        try XCTSkipUnless(discExists(disc))
        let data = try provider(for: disc).readFileSync(name: "VTS_01_0.IFO")
        let vts = try VTSParser.parse(data: data, vtsNumber: 1)

        #expect(vts.pgcInfoTable.count >= 1)
        #expect(vts.pgcInfoTable[0].cellPlaybackTable.count >= 1)
        #expect(vts.pgcInfoTable[0].postCommands.count >= 1)
    }
}

// MARK: - Disc 03: Multi-chapter

@Suite("Real Disc 03 — Multi Chapter")
struct Disc03Tests {
    let disc = "disc_03_multi_chapter"

    @Test("Title has multiple chapters via PTT")
    func multipleChapters() throws {
        try XCTSkipUnless(discExists(disc))
        let data = try provider(for: disc).readFileSync(name: "VTS_01_0.IFO")
        let vts = try VTSParser.parse(data: data, vtsNumber: 1)

        // dvdauthor with chapters="0,3,6" on a 9s clip → 3 chapters
        #expect(vts.partOfTitleSearchTable.count >= 1)
        #expect(vts.partOfTitleSearchTable[0].count >= 3)
    }

    @Test("PGC has multiple cells matching chapters")
    func multipleCells() throws {
        try XCTSkipUnless(discExists(disc))
        let data = try provider(for: disc).readFileSync(name: "VTS_01_0.IFO")
        let vts = try VTSParser.parse(data: data, vtsNumber: 1)

        #expect(vts.pgcInfoTable[0].cellPlaybackTable.count >= 3)
    }
}

// MARK: - Disc 04: Multi audio

@Suite("Real Disc 04 — Multi Audio")
struct Disc04Tests {
    let disc = "disc_04_multi_audio"

    @Test("VTS has 3 audio streams")
    func threeAudioStreams() throws {
        try XCTSkipUnless(discExists(disc))
        let data = try provider(for: disc).readFileSync(name: "VTS_01_0.IFO")
        let vts = try VTSParser.parse(data: data, vtsNumber: 1)

        #expect(vts.audioAttributes.count == 3)
    }

    @Test("Audio languages are en, fr, de")
    func audioLanguages() throws {
        try XCTSkipUnless(discExists(disc))
        let data = try provider(for: disc).readFileSync(name: "VTS_01_0.IFO")
        let vts = try VTSParser.parse(data: data, vtsNumber: 1)

        let langs = vts.audioAttributes.map { $0.languageCode }
        #expect(langs.contains("en"))
        #expect(langs.contains("fr"))
        #expect(langs.contains("de"))
    }

    @Test("Audio codec is AC3")
    func audioCodec() throws {
        try XCTSkipUnless(discExists(disc))
        let data = try provider(for: disc).readFileSync(name: "VTS_01_0.IFO")
        let vts = try VTSParser.parse(data: data, vtsNumber: 1)

        for attr in vts.audioAttributes {
            #expect(attr.codingMode == .ac3)
        }
    }
}

// MARK: - Disc 05: Subtitles

@Suite("Real Disc 05 — Subtitles")
struct Disc05Tests {
    let disc = "disc_05_subtitles"

    @Test("VTS has subpicture streams")
    func subpictureStreams() throws {
        try XCTSkipUnless(discExists(disc))
        let data = try provider(for: disc).readFileSync(name: "VTS_01_0.IFO")
        let vts = try VTSParser.parse(data: data, vtsNumber: 1)

        #expect(vts.subpictureAttributes.count >= 2)
    }

    @Test("Subpicture languages are en, fr")
    func subpictureLanguages() throws {
        try XCTSkipUnless(discExists(disc))
        let data = try provider(for: disc).readFileSync(name: "VTS_01_0.IFO")
        let vts = try VTSParser.parse(data: data, vtsNumber: 1)

        let langs = vts.subpictureAttributes.map { $0.languageCode }
        #expect(langs.contains("en"))
        #expect(langs.contains("fr"))
    }
}

// MARK: - Disc 06: Multi title (one titleset)

@Suite("Real Disc 06 — Multi Title")
struct Disc06Tests {
    let disc = "disc_06_multi_title"

    @Test("VMG has 3 titles all in VTS 1")
    func threeTitles() throws {
        try XCTSkipUnless(discExists(disc))
        let data = try provider(for: disc).readFileSync(name: "VIDEO_TS.IFO")
        let vmg = try VMGParser.parse(data: data)

        #expect(vmg.titleSearchPointers.count == 3)
        for tsp in vmg.titleSearchPointers {
            #expect(tsp.vtsNumber == 1)
        }
    }

    @Test("VTS has 3 PGCs")
    func threePGCs() throws {
        try XCTSkipUnless(discExists(disc))
        let data = try provider(for: disc).readFileSync(name: "VTS_01_0.IFO")
        let vts = try VTSParser.parse(data: data, vtsNumber: 1)

        #expect(vts.pgcInfoTable.count == 3)
    }

    @Test("Full disc loads and all 3 titles resolve")
    func allTitlesResolve() async throws {
        try XCTSkipUnless(discExists(disc))
        let info = try await DVDDiscLoader.load(provider: provider(for: disc))

        #expect(info.titleCount == 3)
        for i in 1...3 {
            #expect(info.lookupTitle(i) != nil)
        }
    }
}

// MARK: - Disc 07: Multi titleset

@Suite("Real Disc 07 — Multi Titleset")
struct Disc07Tests {
    let disc = "disc_07_multi_titleset"

    @Test("VMG has 3 VTS")
    func threeVTS() throws {
        try XCTSkipUnless(discExists(disc))
        let data = try provider(for: disc).readFileSync(name: "VIDEO_TS.IFO")
        let vmg = try VMGParser.parse(data: data)

        #expect(vmg.numberOfVTS == 3)
        #expect(vmg.titleSearchPointers.count == 3)
    }

    @Test("Each title points to a different VTS")
    func titlesInDifferentVTS() throws {
        try XCTSkipUnless(discExists(disc))
        let data = try provider(for: disc).readFileSync(name: "VIDEO_TS.IFO")
        let vmg = try VMGParser.parse(data: data)

        let vtsNumbers = Set(vmg.titleSearchPointers.map { $0.vtsNumber })
        #expect(vtsNumbers.count == 3)
    }

    @Test("All 3 VTS IFOs parse")
    func allVTSParse() throws {
        try XCTSkipUnless(discExists(disc))
        let p = provider(for: disc)
        for vtsNum in 1...3 {
            let name = String(format: "VTS_%02d_0.IFO", vtsNum)
            let data = try p.readFileSync(name: name)
            let vts = try VTSParser.parse(data: data, vtsNumber: vtsNum)
            #expect(vts.pgcInfoTable.count >= 1)
        }
    }

    @Test("Full disc loads")
    func discLoads() async throws {
        try XCTSkipUnless(discExists(disc))
        let info = try await DVDDiscLoader.load(provider: provider(for: disc))
        #expect(info.vtsList.count == 3)
        #expect(info.titleCount == 3)
    }
}

// MARK: - Disc 08: Pre/post commands

@Suite("Real Disc 08 — Pre/Post Commands")
struct Disc08Tests {
    let disc = "disc_08_pre_post_commands"

    @Test("VTS PGC has pre and post commands")
    func prePostCommands() throws {
        try XCTSkipUnless(discExists(disc))
        let data = try provider(for: disc).readFileSync(name: "VTS_01_0.IFO")
        let vts = try VTSParser.parse(data: data, vtsNumber: 1)

        #expect(vts.pgcInfoTable.count >= 1)
        // dvdauthor: pre sets g0=1, post conditionally calls menu
        let pgc = vts.pgcInfoTable[0]
        let totalCommands = pgc.preCommands.count + pgc.postCommands.count
        #expect(totalCommands >= 1)
    }

    @Test("VMG FP_PGC has commands")
    func vmgFpPgc() throws {
        try XCTSkipUnless(discExists(disc))
        let data = try provider(for: disc).readFileSync(name: "VIDEO_TS.IFO")
        let vmg = try VMGParser.parse(data: data)

        // dvdauthor puts simple VMGM menus in FP_PGC
        let totalCommands = vmg.firstPlayPGC.preCommands.count + vmg.firstPlayPGC.postCommands.count
        #expect(totalCommands >= 1)
    }
}

// MARK: - Disc 09: GPRM conditional

@Suite("Real Disc 09 — GPRM Conditional")
struct Disc09Tests {
    let disc = "disc_09_gprm_conditional"

    @Test("Two PGCs with commands")
    func twoPGCsWithCommands() throws {
        try XCTSkipUnless(discExists(disc))
        let data = try provider(for: disc).readFileSync(name: "VTS_01_0.IFO")
        let vts = try VTSParser.parse(data: data, vtsNumber: 1)

        #expect(vts.pgcInfoTable.count == 2)
        // Both PGCs should have some commands (pre/post)
        for pgc in vts.pgcInfoTable {
            let totalCommands = pgc.preCommands.count + pgc.postCommands.count
            #expect(totalCommands >= 1)
        }
    }

    @Test("Full disc loads")
    func discLoads() async throws {
        try XCTSkipUnless(discExists(disc))
        let info = try await DVDDiscLoader.load(provider: provider(for: disc))
        #expect(info.titleCount == 2)
    }
}

// MARK: - Disc 10: Multi-angle

@Suite("Real Disc 10 — Multi Angle")
struct Disc10Tests {
    let disc = "disc_10_multi_angle"

    @Test("VMG reports angles")
    func anglesReported() throws {
        try XCTSkipUnless(discExists(disc))
        let data = try provider(for: disc).readFileSync(name: "VIDEO_TS.IFO")
        let vmg = try VMGParser.parse(data: data)

        // The multi-angle disc should report > 1 angle in TT_SRPT
        // Note: interleave_angles.py must patch the VMG for this to be > 1
        #expect(vmg.titleSearchPointers.count >= 1)
        #expect(vmg.titleSearchPointers[0].numberOfAngles >= 2)
    }

    @Test("VTS parses with angle cells")
    func vtsParses() throws {
        try XCTSkipUnless(discExists(disc))
        let data = try provider(for: disc).readFileSync(name: "VTS_01_0.IFO")
        let vts = try VTSParser.parse(data: data, vtsNumber: 1)

        #expect(vts.pgcInfoTable.count >= 1)
        // Multi-angle cells should have non-normal block mode
        let angleCells = vts.pgcInfoTable[0].cellPlaybackTable.filter {
            $0.blockMode != .notInBlock
        }
        #expect(angleCells.count >= 2)
    }
}

// MARK: - Disc 11: Chapter loop

@Suite("Real Disc 11 — Chapter Loop")
struct Disc11Tests {
    let disc = "disc_11_chapter_loop"

    @Test("PGC has commands for looping")
    func loopCommands() throws {
        try XCTSkipUnless(discExists(disc))
        let data = try provider(for: disc).readFileSync(name: "VTS_01_0.IFO")
        let vts = try VTSParser.parse(data: data, vtsNumber: 1)

        let pgc = vts.pgcInfoTable[0]
        let totalCommands = pgc.preCommands.count + pgc.postCommands.count
        #expect(totalCommands >= 1)
    }

    @Test("Full disc loads")
    func discLoads() async throws {
        try XCTSkipUnless(discExists(disc))
        let info = try await DVDDiscLoader.load(provider: provider(for: disc))
        #expect(info.titleCount == 1)
    }
}

// MARK: - Disc 12: PAL

@Suite("Real Disc 12 — PAL")
struct Disc12Tests {
    let disc = "disc_12_pal"

    @Test("VTS has PAL video standard")
    func palVideo() throws {
        try XCTSkipUnless(discExists(disc))
        let data = try provider(for: disc).readFileSync(name: "VTS_01_0.IFO")
        let vts = try VTSParser.parse(data: data, vtsNumber: 1)

        #expect(vts.videoAttributes.standard == .pal)
    }

    @Test("VMG parses for PAL disc")
    func vmgParses() throws {
        try XCTSkipUnless(discExists(disc))
        let data = try provider(for: disc).readFileSync(name: "VIDEO_TS.IFO")
        let vmg = try VMGParser.parse(data: data)

        // dvdauthor may leave VMG menu attributes zeroed for discs without VMGM menus
        #expect(vmg.numberOfVTS == 1)
        #expect(vmg.titleSearchPointers.count == 1)
    }

    @Test("Full disc loads")
    func discLoads() async throws {
        try XCTSkipUnless(discExists(disc))
        let info = try await DVDDiscLoader.load(provider: provider(for: disc))
        #expect(info.titleCount == 1)
    }
}

// MARK: - Skip helper

private func XCTSkipUnless(_ condition: Bool) throws {
    if !condition {
        throw SkipError()
    }
}

private struct SkipError: Error {}
