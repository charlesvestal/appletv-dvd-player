import Testing
@testable import DVDKit

@Suite("VOBFileMap Tests")
struct VOBFileMapTests {

    @Test("Resolve sector in single region")
    func singleRegion() {
        let map = VOBFileMap(regions: [
            .init(filename: "VTS_01_1.VOB", startSector: 0, sectorCount: 100)
        ])
        let result = map.resolve(sector: 50)
        #expect(result?.filename == "VTS_01_1.VOB")
        #expect(result?.byteOffset == 50 * 2048)
    }

    @Test("Resolve sector across multi-file boundary")
    func multiFile() {
        let map = VOBFileMap(regions: [
            .init(filename: "VTS_01_1.VOB", startSector: 0, sectorCount: 100),
            .init(filename: "VTS_01_2.VOB", startSector: 100, sectorCount: 200),
        ])

        // Sector 99 → first file
        let r1 = map.resolve(sector: 99)
        #expect(r1?.filename == "VTS_01_1.VOB")
        #expect(r1?.byteOffset == 99 * 2048)

        // Sector 100 → second file, offset 0
        let r2 = map.resolve(sector: 100)
        #expect(r2?.filename == "VTS_01_2.VOB")
        #expect(r2?.byteOffset == 0)

        // Sector 150 → second file, offset 50*2048
        let r3 = map.resolve(sector: 150)
        #expect(r3?.filename == "VTS_01_2.VOB")
        #expect(r3?.byteOffset == 50 * 2048)
    }

    @Test("Resolve sector beyond regions returns nil")
    func outOfRange() {
        let map = VOBFileMap(regions: [
            .init(filename: "VTS_01_1.VOB", startSector: 0, sectorCount: 100),
        ])
        #expect(map.resolve(sector: 100) == nil)
        #expect(map.resolve(sector: 999) == nil)
    }

    @Test("Empty map resolve returns nil")
    func emptyMap() {
        let map = VOBFileMap(regions: [])
        #expect(map.resolve(sector: 0) == nil)
    }

    @Test("Total sectors computed correctly")
    func totalSectors() {
        let map = VOBFileMap(regions: [
            .init(filename: "VTS_01_1.VOB", startSector: 0, sectorCount: 100),
            .init(filename: "VTS_01_2.VOB", startSector: 100, sectorCount: 200),
        ])
        #expect(map.totalSectors == 300)
    }

    @Test("Total sectors for empty map is zero")
    func totalSectorsEmpty() {
        let map = VOBFileMap(regions: [])
        #expect(map.totalSectors == 0)
    }
}
