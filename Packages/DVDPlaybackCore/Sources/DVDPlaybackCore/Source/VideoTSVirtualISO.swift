import Foundation

/// A virtual UDF disc image backed by individual files read over SMB.
///
/// Metadata sectors (VRS, AVDP, VDS, FSD, ICBs, FIDs) are pre-built in memory.
/// File data sectors are routed to individual SMB file reads on demand.
/// Gaps return zeros.
public final class VideoTSVirtualISO: SeekableDataSource, @unchecked Sendable {
    private let client: SMBClientProtocol
    private let basePath: String

    /// Pre-built metadata sectors keyed by sector number.
    private let metadataSectors: [UInt32: Data]

    /// File regions sorted by start sector for binary search lookup.
    private let fileRegions: [FileRegion]

    /// Total virtual disc size in bytes.
    private let totalSize: Int64

    private struct FileRegion {
        let startSector: UInt32
        let sectorCount: UInt32
        let filePath: String
        let fileSize: Int64
    }

    /// Create a virtual ISO from a list of DVD files.
    /// - Parameters:
    ///   - client: SMB client for reading file data
    ///   - basePath: Path to the VIDEO_TS directory on the SMB share
    ///   - files: Sorted list of (name, size) tuples in DVD canonical order
    public init(client: SMBClientProtocol, basePath: String, files: [(name: String, size: Int64)]) {
        self.client = client
        self.basePath = basePath

        let sectorSize = UInt32(UDFBuilder.sectorSize)

        // --- Layout computation ---
        // Partition starts at sector 257
        let partitionStart: UInt32 = 257

        // P+0: File Set Descriptor
        // P+1: Root Directory File Entry
        // P+2: Root Directory FIDs
        // P+3: VIDEO_TS Directory File Entry
        // P+4: VIDEO_TS FIDs (may span multiple sectors)
        // Then: per-file File Entries (ICBs), one sector each
        // Then: file data regions

        // Calculate FID space for root directory (just parent ".." + VIDEO_TS entry)
        // and VIDEO_TS directory (parent ".." + one FID per file)

        // Root dir FIDs: parent entry + VIDEO_TS directory entry
        let rootParentFID = UDFBuilder.fileIdentifierDescriptor(
            location: 0, parentEntry: true, icbLocation: 1)
        let videoTSDirFID = UDFBuilder.fileIdentifierDescriptor(
            location: 0, parentEntry: false, name: "VIDEO_TS",
            isDirectory: true, icbLocation: 3)
        let rootFIDsData = rootParentFID + videoTSDirFID

        // VIDEO_TS dir FIDs: parent entry + one per file
        var videoTSFIDsData = UDFBuilder.fileIdentifierDescriptor(
            location: 0, parentEntry: true, icbLocation: 3)

        // We need to know where file ICBs will be placed.
        // VIDEO_TS FIDs may span multiple sectors.
        let videoTSFIDsStartSector: UInt32 = 4 // partition-relative
        // First pass: build FIDs with placeholder ICB locations
        var fileFIDSizes: [Int] = []
        for file in files {
            let fid = UDFBuilder.fileIdentifierDescriptor(
                location: 0, parentEntry: false, name: file.name,
                isDirectory: false, icbLocation: 0)
            fileFIDSizes.append(fid.count)
        }
        let totalFIDDataSize = videoTSFIDsData.count + fileFIDSizes.reduce(0, +)
        let videoTSFIDsSectorCount = UInt32((totalFIDDataSize + Int(sectorSize) - 1) / Int(sectorSize))

        // File ICBs start after the VIDEO_TS FIDs
        let fileICBsStart = videoTSFIDsStartSector + videoTSFIDsSectorCount
        let fileCount = UInt32(files.count)

        // File data starts after all ICBs
        let fileDataStart = fileICBsStart + fileCount

        // Now rebuild VIDEO_TS FIDs with correct ICB locations
        videoTSFIDsData = UDFBuilder.fileIdentifierDescriptor(
            location: 0, parentEntry: true, icbLocation: 3)
        for (i, file) in files.enumerated() {
            let icbSector = fileICBsStart + UInt32(i)
            let fid = UDFBuilder.fileIdentifierDescriptor(
                location: 0, parentEntry: false, name: file.name,
                isDirectory: false, icbLocation: icbSector)
            videoTSFIDsData.append(fid)
        }

        // --- Build metadata sectors ---
        var metadata: [UInt32: Data] = [:]

        // VRS at sectors 16-18 (absolute)
        metadata[16] = UDFBuilder.bea01()
        metadata[17] = UDFBuilder.nsr02()
        metadata[18] = UDFBuilder.tea01()

        // AVDP at sector 256 (absolute)
        metadata[256] = UDFBuilder.anchorVDP(mainVDSStart: 32, mainVDSLength: 5)

        // Main VDS at sectors 32-36 (absolute)
        // Calculate total partition length
        var nextDataSector = fileDataStart
        for file in files {
            let fileSectors = UInt32((file.size + Int64(sectorSize) - 1) / Int64(sectorSize))
            nextDataSector += fileSectors
        }
        let partitionLength = nextDataSector

        metadata[32] = UDFBuilder.primaryVolumeDescriptor(location: 32)
        metadata[33] = UDFBuilder.partitionDescriptor(
            location: 33, partitionStart: partitionStart, partitionLength: partitionLength)
        metadata[34] = UDFBuilder.logicalVolumeDescriptor(location: 34, fsdLocation: 0)
        metadata[35] = UDFBuilder.unallocatedSpaceDescriptor(location: 35)
        metadata[36] = UDFBuilder.terminatingDescriptor(location: 36)

        // Partition-relative metadata (stored at absolute sector = partitionStart + relative)

        // P+0: File Set Descriptor
        metadata[partitionStart + 0] = UDFBuilder.fileSetDescriptor(location: 0, rootICBLocation: 1)

        // P+1: Root Directory File Entry
        let rootDirAllocDesc = UDFBuilder.shortAD(
            length: UInt32(rootFIDsData.count), position: 2)
        metadata[partitionStart + 1] = UDFBuilder.directoryFileEntry(
            location: 1, dataLength: UInt32(rootFIDsData.count),
            allocDescriptor: rootDirAllocDesc)

        // P+2: Root Directory FIDs
        var rootFIDsSector = Data(count: Int(sectorSize))
        rootFIDsSector.replaceSubrange(0..<rootFIDsData.count, with: rootFIDsData)
        metadata[partitionStart + 2] = rootFIDsSector

        // P+3: VIDEO_TS Directory File Entry
        let videoTSDirAllocDesc = UDFBuilder.shortAD(
            length: UInt32(videoTSFIDsData.count),
            position: videoTSFIDsStartSector)
        metadata[partitionStart + 3] = UDFBuilder.directoryFileEntry(
            location: 3, dataLength: UInt32(videoTSFIDsData.count),
            allocDescriptor: videoTSDirAllocDesc)

        // P+4+: VIDEO_TS FIDs (potentially multi-sector)
        for sectorIdx in 0..<videoTSFIDsSectorCount {
            let byteStart = Int(sectorIdx) * Int(sectorSize)
            let byteEnd = min(byteStart + Int(sectorSize), videoTSFIDsData.count)
            var sectorData = Data(count: Int(sectorSize))
            if byteStart < videoTSFIDsData.count {
                let slice = videoTSFIDsData[byteStart..<byteEnd]
                sectorData.replaceSubrange(0..<slice.count, with: slice)
            }
            metadata[partitionStart + videoTSFIDsStartSector + sectorIdx] = sectorData
        }

        // Per-file ICBs and data regions
        var regions: [FileRegion] = []
        var currentDataSector = fileDataStart

        for (i, file) in files.enumerated() {
            let icbSector = fileICBsStart + UInt32(i)
            let fileSectorCount = UInt32((file.size + Int64(sectorSize) - 1) / Int64(sectorSize))

            let allocDesc = UDFBuilder.shortAD(
                length: UInt32(file.size), position: currentDataSector)
            metadata[partitionStart + icbSector] = UDFBuilder.fileFileEntry(
                location: icbSector, fileSize: UInt64(file.size),
                allocDescriptor: allocDesc)

            let filePath: String
            if basePath.hasSuffix("/") {
                filePath = basePath + file.name
            } else {
                filePath = basePath + "/" + file.name
            }

            regions.append(FileRegion(
                startSector: partitionStart + currentDataSector,
                sectorCount: fileSectorCount,
                filePath: filePath,
                fileSize: file.size
            ))

            currentDataSector += fileSectorCount
        }

        self.metadataSectors = metadata
        self.fileRegions = regions
        self.totalSize = Int64(partitionStart + nextDataSector) * Int64(sectorSize)
    }

    // MARK: - SeekableDataSource

    public func read(offset: Int64, length: Int) async throws -> Data {
        guard length > 0 else { return Data() }

        let sectorSize = UDFBuilder.sectorSize
        var result = Data(count: length)
        var bytesRead = 0

        while bytesRead < length {
            let currentOffset = offset + Int64(bytesRead)
            let remaining = length - bytesRead
            let sectorNumber = UInt32(currentOffset / Int64(sectorSize))
            let offsetInSector = Int(currentOffset % Int64(sectorSize))
            let bytesInSector = min(remaining, sectorSize - offsetInSector)

            let sectorData: Data
            if let meta = metadataSectors[sectorNumber] {
                sectorData = meta
            } else if let region = findFileRegion(sector: sectorNumber) {
                sectorData = try await readFileSector(
                    region: region, sector: sectorNumber)
            } else {
                // Zero-fill
                bytesRead += bytesInSector
                continue
            }

            let start = offsetInSector
            let end = min(start + bytesInSector, sectorData.count)
            if start < end {
                result.replaceSubrange(bytesRead..<(bytesRead + end - start),
                                       with: sectorData[start..<end])
            }
            bytesRead += bytesInSector
        }

        return result
    }

    public func fileSize() async throws -> Int64 {
        totalSize
    }

    // MARK: - Private Helpers

    /// Binary search for the file region containing the given absolute sector.
    private func findFileRegion(sector: UInt32) -> FileRegion? {
        var lo = 0
        var hi = fileRegions.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            let region = fileRegions[mid]
            if sector < region.startSector {
                hi = mid - 1
            } else if sector >= region.startSector + region.sectorCount {
                lo = mid + 1
            } else {
                return region
            }
        }
        return nil
    }

    /// Read a single sector's worth of data from an SMB file.
    private func readFileSector(region: FileRegion, sector: UInt32) async throws -> Data {
        let sectorSize = UDFBuilder.sectorSize
        let sectorInFile = sector - region.startSector
        let fileOffset = Int64(sectorInFile) * Int64(sectorSize)
        let bytesToRead = min(Int64(sectorSize), region.fileSize - fileOffset)

        guard bytesToRead > 0 else {
            return Data(count: sectorSize)
        }

        let start = UInt64(fileOffset)
        let end = start + UInt64(bytesToRead)
        var data = try await client.contents(atPath: region.filePath, range: start..<end)

        // Pad to full sector if this is the last partial sector
        if data.count < sectorSize {
            data.append(Data(count: sectorSize - data.count))
        }
        return data
    }
}
