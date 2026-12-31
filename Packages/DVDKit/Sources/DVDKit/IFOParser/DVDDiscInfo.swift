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
        // 1. Read and parse VIDEO_TS.IFO
        let vmgData: Data
        do {
            let vmgSize = try await provider.fileSize(name: "VIDEO_TS.IFO")
            vmgData = try await provider.readFile(name: "VIDEO_TS.IFO", offset: 0, length: Int(vmgSize))
        } catch {
            throw DVDDiscLoaderError.vmgNotFound
        }

        let vmg: VMGInfo
        do {
            vmg = try VMGParser.parse(data: vmgData)
        } catch {
            throw DVDDiscLoaderError.vmgParseFailed(error)
        }

        // 2. Read and parse each VTS IFO
        var vtsList: [VTSInfo] = []
        for vtsNum in 1...Int(vmg.numberOfVTS) {
            let filename = String(format: "VTS_%02d_0.IFO", vtsNum)
            do {
                let vtsSize = try await provider.fileSize(name: filename)
                let vtsData = try await provider.readFile(name: filename, offset: 0, length: Int(vtsSize))
                let vtsInfo = try VTSParser.parse(data: vtsData, vtsNumber: vtsNum)
                vtsList.append(vtsInfo)
            } catch {
                throw DVDDiscLoaderError.vtsParseFailed(vtsNumber: vtsNum, error)
            }
        }

        return DVDDiscInfo(vmg: vmg, vtsList: vtsList)
    }
}
