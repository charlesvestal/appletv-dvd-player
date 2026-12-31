import Foundation

/// Reads 2048-byte DVD sectors from VOB files. It loads the sectors that come next in the
/// background, so a slow moment on the network does not interrupt playback.
public actor VOBReader {
    /// 256 sectors are 512 KB, about half a second of video.
    static let chunkSectors: UInt32 = 256
    /// Chunks to load ahead. Large enough to also cover the jumps between interleaved angles.
    static let chunksAhead: UInt32 = 16
    /// Chunks to keep behind the current one.
    static let chunksBehind: UInt32 = 4

    private let provider: DVDFileProvider
    private var fileMap: VOBFileMap?
    private var chunks: [UInt32: Data] = [:]
    private var loading: [UInt32: Task<Data, Error>] = [:]
    /// Goes up when the file map changes, so that old reads are not stored.
    private var generation = 0
    private var position: UInt32 = 0
    private var isReadingAhead = false

    public init(provider: DVDFileProvider) {
        self.provider = provider
    }

    public func setFileMap(_ map: VOBFileMap) {
        fileMap = map
        generation += 1
        chunks = [:]
        for task in loading.values { task.cancel() }
        loading = [:]
    }

    /// Read one sector.
    public func readSector(_ sector: UInt32) async throws -> Data {
        let index = sector / Self.chunkSectors
        if index != position || chunks[index] == nil {
            position = index
            chunks = chunks.filter { $0.key + Self.chunksBehind >= index && $0.key <= index + Self.chunksAhead }
        }
        let data = try await chunk(index)
        startReadingAhead()

        let start = Int(sector % Self.chunkSectors) * Int(VOBFileMap.sectorSize)
        let end = start + Int(VOBFileMap.sectorSize)
        guard end <= data.count else { throw VOBReaderError.sectorNotAvailable(sector) }
        return data[(data.startIndex + start)..<(data.startIndex + end)]
    }

    private func chunk(_ index: UInt32) async throws -> Data {
        if let data = chunks[index] { return data }
        if let task = loading[index] { return try await task.value }
        guard let fileMap else { throw VOBReaderError.noFileMap }

        let task = Task { [provider] in try await Self.read(index, map: fileMap, provider: provider) }
        loading[index] = task
        let started = generation
        do {
            let data = try await task.value
            if started == generation {
                chunks[index] = data
                loading[index] = nil
            }
            return data
        } catch {
            if started == generation { loading[index] = nil }
            throw error
        }
    }

    /// Load one chunk after another, so the sector that playback waits for has at most one
    /// other read in its way.
    private func startReadingAhead() {
        guard !isReadingAhead, nextMissingChunk != nil else { return }
        isReadingAhead = true
        Task {
            while let next = nextMissingChunk {
                // The error comes up again if playback gets there.
                do { _ = try await chunk(next) } catch { break }
            }
            isReadingAhead = false
        }
    }

    private var nextMissingChunk: UInt32? {
        guard let total = fileMap?.totalSectors, total > 0 else { return nil }
        let last = min(position + Self.chunksAhead, (total - 1) / Self.chunkSectors)
        guard position < last else { return nil }
        return (position + 1...last).first { chunks[$0] == nil }
    }

    /// Read a chunk, which can span two files.
    private static func read(_ index: UInt32, map: VOBFileMap, provider: DVDFileProvider) async throws -> Data {
        var result = Data()
        var sector = index * chunkSectors
        let end = min(sector + chunkSectors, map.totalSectors)
        while sector < end, let region = map.regions.last(where: { $0.startSector <= sector }) {
            let count = min(end, region.startSector + region.sectorCount) - sector
            let length = Int(count) * Int(VOBFileMap.sectorSize)
            let data = try await provider.readFile(
                name: region.filename, offset: UInt64(sector - region.startSector) * VOBFileMap.sectorSize, length: length)
            result += data
            // The file is shorter than expected.
            guard data.count == length else { break }
            sector += count
        }
        return result
    }
}

public enum VOBReaderError: Error {
    case sectorNotAvailable(UInt32)
    case noFileMap
}
