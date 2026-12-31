import Foundation

/// Reads 2048-byte DVD sectors from VOB files via a DVDFileProvider, with read-ahead buffering.
public actor VOBReader {
    private let provider: DVDFileProvider
    private var fileMap: VOBFileMap?
    private var readAheadBuffer: [UInt32: Data] = [:]
    private let readAheadSize: Int = 64

    public init(provider: DVDFileProvider) {
        self.provider = provider
    }

    public func setFileMap(_ map: VOBFileMap) {
        self.fileMap = map
        readAheadBuffer.removeAll()
    }

    /// Read a single 2048-byte sector. Uses read-ahead for efficiency.
    public func readSector(_ sector: UInt32) async throws -> Data {
        if let cached = readAheadBuffer[sector] {
            return cached
        }

        // Read ahead: fetch `readAheadSize` sectors starting from `sector`
        try await prefetch(from: sector)

        guard let data = readAheadBuffer[sector] else {
            throw VOBReaderError.sectorNotAvailable(sector)
        }
        return data
    }

    /// Invalidate the read-ahead buffer (e.g., on seek or VTS change).
    public func invalidateBuffer() {
        readAheadBuffer.removeAll()
    }

    private func prefetch(from startSector: UInt32) async throws {
        guard let fileMap = fileMap else {
            throw VOBReaderError.noFileMap
        }

        // Evict old entries if buffer is getting large
        if readAheadBuffer.count > readAheadSize * 4 {
            readAheadBuffer.removeAll()
        }

        // Group consecutive sectors by file for batch reads
        var currentFile: String? = nil
        var currentOffset: UInt64 = 0
        var currentCount: Int = 0
        var currentStartSector: UInt32 = 0

        for i in 0..<readAheadSize {
            let sector = startSector + UInt32(i)
            guard let resolved = fileMap.resolve(sector: sector) else { break }

            if resolved.filename == currentFile,
               resolved.byteOffset == currentOffset + UInt64(currentCount) * VOBFileMap.sectorSize {
                // Consecutive in same file — extend batch
                currentCount += 1
            } else {
                // Flush previous batch
                if let file = currentFile, currentCount > 0 {
                    try await readBatch(file: file, offset: currentOffset,
                                       count: currentCount, startSector: currentStartSector)
                }
                // Start new batch
                currentFile = resolved.filename
                currentOffset = resolved.byteOffset
                currentCount = 1
                currentStartSector = sector
            }
        }

        // Flush final batch
        if let file = currentFile, currentCount > 0 {
            try await readBatch(file: file, offset: currentOffset,
                               count: currentCount, startSector: currentStartSector)
        }
    }

    private func readBatch(file: String, offset: UInt64, count: Int, startSector: UInt32) async throws {
        let totalBytes = count * Int(VOBFileMap.sectorSize)
        let data = try await provider.readFile(name: file, offset: offset, length: totalBytes)

        for i in 0..<count {
            let sector = startSector + UInt32(i)
            let byteOffset = i * Int(VOBFileMap.sectorSize)
            let end = min(byteOffset + Int(VOBFileMap.sectorSize), data.count)
            if byteOffset < data.count {
                readAheadBuffer[sector] = data[byteOffset..<end]
            }
        }
    }
}

public enum VOBReaderError: Error {
    case sectorNotAvailable(UInt32)
    case noFileMap
}
