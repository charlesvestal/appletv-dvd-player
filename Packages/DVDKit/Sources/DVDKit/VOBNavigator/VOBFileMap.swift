import Foundation

/// Maps logical VOB sectors to physical file regions (filename + byte offset).
public struct VOBFileMap: Sendable, Equatable {

    /// A contiguous region of sectors within a single VOB file.
    public struct Region: Sendable, Equatable {
        public let filename: String
        public let startSector: UInt32
        public let sectorCount: UInt32

        public init(filename: String, startSector: UInt32, sectorCount: UInt32) {
            self.filename = filename
            self.startSector = startSector
            self.sectorCount = sectorCount
        }
    }

    /// Sorted by startSector.
    public let regions: [Region]

    public init(regions: [Region]) {
        self.regions = regions
    }

    /// DVD sector size in bytes.
    public static let sectorSize: UInt64 = 2048

    /// Build a file map for VTS title VOBs (VTS_xx_1.VOB, VTS_xx_2.VOB, ...).
    public static func forTitleVOBs(vtsNumber: Int, provider: DVDFileProvider) async throws -> VOBFileMap {
        var regions: [Region] = []
        var currentSector: UInt32 = 0

        for part in 1...9 {
            let filename = String(format: "VTS_%02d_%d.VOB", vtsNumber, part)
            let size: UInt64
            do {
                size = try await provider.fileSize(name: filename)
            } catch {
                break // no more parts
            }
            let sectorCount = UInt32(size / sectorSize)
            if sectorCount > 0 {
                regions.append(Region(filename: filename, startSector: currentSector, sectorCount: sectorCount))
                currentSector += sectorCount
            }
        }

        return VOBFileMap(regions: regions)
    }

    /// Build a file map for VMG menu VOBs (VIDEO_TS.VOB).
    public static func forMenuVOBs(provider: DVDFileProvider) async throws -> VOBFileMap {
        let filename = "VIDEO_TS.VOB"
        let size: UInt64
        do {
            size = try await provider.fileSize(name: filename)
        } catch {
            return VOBFileMap(regions: [])
        }
        let sectorCount = UInt32(size / sectorSize)
        let region = Region(filename: filename, startSector: 0, sectorCount: sectorCount)
        return VOBFileMap(regions: [region])
    }

    /// Build a file map for VTS menu VOBs (VTS_xx_0.VOB).
    public static func forVTSMenuVOBs(vtsNumber: Int, provider: DVDFileProvider) async throws -> VOBFileMap {
        let filename = String(format: "VTS_%02d_0.VOB", vtsNumber)
        let size: UInt64
        do {
            size = try await provider.fileSize(name: filename)
        } catch {
            return VOBFileMap(regions: [])
        }
        let sectorCount = UInt32(size / sectorSize)
        let region = Region(filename: filename, startSector: 0, sectorCount: sectorCount)
        return VOBFileMap(regions: [region])
    }

    /// Resolve a logical sector to a filename and byte offset.
    public func resolve(sector: UInt32) -> (filename: String, byteOffset: UInt64)? {
        // Binary search for the region containing this sector
        var lo = 0
        var hi = regions.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            let region = regions[mid]
            let regionEnd = region.startSector + region.sectorCount
            if sector < region.startSector {
                hi = mid - 1
            } else if sector >= regionEnd {
                lo = mid + 1
            } else {
                let offsetInRegion = UInt64(sector - region.startSector) * VOBFileMap.sectorSize
                return (region.filename, offsetInRegion)
            }
        }
        return nil
    }

    /// Total number of sectors across all regions.
    public var totalSectors: UInt32 {
        guard let last = regions.last else { return 0 }
        return last.startSector + last.sectorCount
    }
}
