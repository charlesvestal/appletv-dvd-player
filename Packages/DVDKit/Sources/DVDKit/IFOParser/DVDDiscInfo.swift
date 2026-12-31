import Foundation

/// Complete parsed disc structure: VMG + all VTS IFO files.
public struct DVDDiscInfo: Sendable, Equatable {
    /// Video Manager info (from VIDEO_TS.IFO).
    public let vmg: VMGInfo
    /// Video Title Sets (from VTS_01_0.IFO, VTS_02_0.IFO, etc.), indexed 0-based.
    public let vtsList: [VTSInfo]

    /// Total number of titles on the disc.
    public var titleCount: Int { vmg.titleSearchPointers.count }

    /// Look up the VTS and PGC for a given global title number (1-based).
    public func lookupTitle(_ titleNumber: Int) -> (vts: VTSInfo, pgcIndex: Int)? {
        guard titleNumber >= 1 && titleNumber <= vmg.titleSearchPointers.count else { return nil }
        let tsp = vmg.titleSearchPointers[titleNumber - 1]
        let vtsIndex = Int(tsp.vtsNumber) - 1
        guard vtsIndex >= 0 && vtsIndex < vtsList.count else { return nil }
        let vts = vtsList[vtsIndex]

        // VTS title number → look up in PTT_SRPT to get PGC number
        let vtsTitleIndex = Int(tsp.vtsTitleNumber) - 1
        guard vtsTitleIndex >= 0 && vtsTitleIndex < vts.partOfTitleSearchTable.count,
              let firstPart = vts.partOfTitleSearchTable[vtsTitleIndex].first else {
            return nil
        }
        let pgcIndex = Int(firstPart.pgcNumber) - 1
        guard pgcIndex >= 0 && pgcIndex < vts.pgcInfoTable.count else { return nil }
        return (vts, pgcIndex)
    }
}

public enum DVDDiscLoaderError: Error {
    case vmgNotFound
    case vmgParseFailed(Error)
    case vtsParseFailed(vtsNumber: Int, Error)
}

/// Loads a complete `DVDDiscInfo` from a `DVDFileProvider`.
public enum DVDDiscLoader {

    public static func load(provider: DVDFileProvider) async throws -> DVDDiscInfo {
        let vmg: VMGInfo
        do {
            vmg = try await read("VIDEO_TS", provider: provider, parse: VMGParser.parse)
        } catch let error as DVDDiscLoaderError {
            throw error
        } catch {
            throw DVDDiscLoaderError.vmgParseFailed(error)
        }

        var vtsList: [VTSInfo] = []
        for number in 0..<Int(vmg.numberOfVTS) {
            do {
                vtsList.append(try await read(String(format: "VTS_%02d_0", number + 1), provider: provider) {
                    try VTSParser.parse(data: $0, vtsNumber: number + 1)
                })
            } catch {
                throw DVDDiscLoaderError.vtsParseFailed(vtsNumber: number + 1, error)
            }
        }
        return DVDDiscInfo(vmg: vmg, vtsList: vtsList)
    }

    /// Read an IFO file, or its backup (BUP) if the file is missing or damaged.
    private static func read<Info>(_ name: String, provider: DVDFileProvider,
                                   parse: (Data) throws -> Info) async throws -> Info {
        func load(_ file: String) async throws -> Data {
            let size: UInt64
            do {
                size = try await provider.fileSize(name: file)
            } catch {
                throw name == "VIDEO_TS" ? DVDDiscLoaderError.vmgNotFound : error
            }
            return try await provider.readFile(name: file, offset: 0, length: Int(size))
        }
        do {
            return try parse(try await load(name + ".IFO"))
        } catch {
            guard let backup = try? await load(name + ".BUP"), let info = try? parse(backup) else { throw error }
            return info
        }
    }
}
