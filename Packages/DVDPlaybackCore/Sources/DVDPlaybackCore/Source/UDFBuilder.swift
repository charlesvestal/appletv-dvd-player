import Foundation

/// Generates minimal UDF 1.02 binary structures for a virtual DVD disc image.
/// These structures allow libdvdread to parse the disc and locate VIDEO_TS files.
public enum UDFBuilder {
    public static let sectorSize = 2048

    // MARK: - Volume Recognition Sequence (sectors 16–19)

    /// BEA01 — Beginning Extended Area Descriptor (sector 16)
    public static func bea01() -> Data {
        var d = Data(count: sectorSize)
        d[0] = 0 // structure type
        d.replaceSubrange(1..<6, with: "BEA01".data(using: .ascii)!)
        d[6] = 1 // structure version
        return d
    }

    /// NSR02 — NSR Descriptor (UDF 1.02) (sector 17)
    public static func nsr02() -> Data {
        var d = Data(count: sectorSize)
        d[0] = 0
        d.replaceSubrange(1..<6, with: "NSR02".data(using: .ascii)!)
        d[6] = 1
        return d
    }

    /// TEA01 — Terminating Extended Area Descriptor (sector 18)
    public static func tea01() -> Data {
        var d = Data(count: sectorSize)
        d[0] = 0
        d.replaceSubrange(1..<6, with: "TEA01".data(using: .ascii)!)
        d[6] = 1
        return d
    }

    // MARK: - Descriptor Tag

    /// Build a 16-byte UDF descriptor tag.
    /// - Parameters:
    ///   - tagID: Tag identifier (e.g., 1=PVD, 2=AVDP, 5=Partition, 6=LVD, 7=Unalloc, 8=Terminator, 256=FSD, 261=FE, 257=FID)
    ///   - location: Tag location (sector number within partition for partition-relative, or absolute)
    ///   - data: The descriptor body (bytes 16..<end) used for CRC computation
    public static func descriptorTag(tagID: UInt16, location: UInt32, data: Data) -> Data {
        var tag = Data(count: 16)
        writeUInt16(&tag, offset: 0, value: tagID)
        writeUInt16(&tag, offset: 2, value: 2) // descriptor version (UDF 1.02)
        // byte 4: tag checksum — computed after filling other fields
        writeUInt16(&tag, offset: 6, value: crcCCITT(data))
        writeUInt16(&tag, offset: 8, value: UInt16(data.count))
        // byte 5: tag serial number = 0
        writeUInt32(&tag, offset: 12, value: location)
        // Compute tag checksum (sum of bytes 0..15, excluding byte 4)
        var sum: UInt8 = 0
        for i in 0..<16 where i != 4 {
            sum = sum &+ tag[i]
        }
        tag[4] = sum
        return tag
    }

    // MARK: - Anchor Volume Descriptor Pointer (sector 256)

    public static func anchorVDP(mainVDSStart: UInt32, mainVDSLength: UInt32) -> Data {
        var body = Data(count: sectorSize - 16)
        // Main Volume Descriptor Sequence Extent (8 bytes: length + location)
        writeUInt32(&body, offset: 0, value: mainVDSLength * UInt32(sectorSize))
        writeUInt32(&body, offset: 4, value: mainVDSStart)
        // Reserve VDS extent — same as main for simplicity
        writeUInt32(&body, offset: 8, value: mainVDSLength * UInt32(sectorSize))
        writeUInt32(&body, offset: 12, value: mainVDSStart)
        let tag = descriptorTag(tagID: 2, location: 256, data: body)
        return tag + body
    }

    // MARK: - Primary Volume Descriptor

    public static func primaryVolumeDescriptor(location: UInt32, volumeID: String = "DVD_VIDEO") -> Data {
        var body = Data(count: sectorSize - 16)
        // VDS Number (offset 0, UInt32) = 0
        // PVD Number (offset 4, UInt32) = 0
        writeDString(&body, offset: 8, value: volumeID, length: 32) // Volume Identifier
        writeUInt16(&body, offset: 40, value: 1) // Volume Sequence Number
        writeUInt16(&body, offset: 42, value: 1) // Maximum Volume Sequence Number
        writeUInt16(&body, offset: 44, value: 1) // Interchange Level
        writeUInt16(&body, offset: 46, value: 1) // Maximum Interchange Level
        writeUInt32(&body, offset: 48, value: 1) // Character Set List
        writeUInt32(&body, offset: 52, value: 1) // Maximum Character Set List
        // Volume Set Identifier (offset 56, 128 bytes dstring)
        writeDString(&body, offset: 56, value: volumeID, length: 128)
        // Descriptor Character Set (offset 184, 64 bytes charspec)
        writeCharSpec(&body, offset: 184)
        // Explanatory Character Set (offset 248, 64 bytes charspec)
        writeCharSpec(&body, offset: 248)
        // Recording Date/Time (offset 360, 12 bytes timestamp) — leave zero
        // Implementation Identifier (offset 376, 32 bytes regid)
        writeRegID(&body, offset: 376, id: "*DVDPlaybackCore")
        let tag = descriptorTag(tagID: 1, location: location, data: body)
        return tag + body
    }

    // MARK: - Partition Descriptor

    public static func partitionDescriptor(
        location: UInt32,
        partitionStart: UInt32,
        partitionLength: UInt32
    ) -> Data {
        var body = Data(count: sectorSize - 16)
        // VDS Number (offset 0) = 1
        writeUInt32(&body, offset: 0, value: 1)
        // Partition Flags (offset 4, UInt16) = 1 (allocated)
        writeUInt16(&body, offset: 4, value: 1)
        // Partition Number (offset 6, UInt16) = 0
        // Partition Contents (offset 8, 32 bytes regid) — "+NSR02"
        writeRegID(&body, offset: 8, id: "+NSR02")
        // Access Type (offset 168, UInt32) = 1 (read-only)
        writeUInt32(&body, offset: 168, value: 1)
        // Partition Starting Location (offset 172, UInt32)
        writeUInt32(&body, offset: 172, value: partitionStart)
        // Partition Length (offset 176, UInt32) in sectors
        writeUInt32(&body, offset: 176, value: partitionLength)
        // Implementation Identifier (offset 180, 32 bytes regid)
        writeRegID(&body, offset: 180, id: "*DVDPlaybackCore")
        let tag = descriptorTag(tagID: 5, location: location, data: body)
        return tag + body
    }

    // MARK: - Logical Volume Descriptor

    public static func logicalVolumeDescriptor(
        location: UInt32,
        volumeID: String = "DVD_VIDEO",
        fsdLocation: UInt32
    ) -> Data {
        var body = Data(count: sectorSize - 16)
        // VDS Number (offset 0) = 2
        writeUInt32(&body, offset: 0, value: 2)
        // Descriptor Character Set (offset 4, 64 bytes charspec)
        writeCharSpec(&body, offset: 4)
        // Logical Volume Identifier (offset 68, 128 bytes dstring)
        writeDString(&body, offset: 68, value: volumeID, length: 128)
        // Logical Block Size (offset 196, UInt32)
        writeUInt32(&body, offset: 196, value: UInt32(sectorSize))
        // Domain Identifier (offset 200, 32 bytes regid) — "*OSTA UDF Compliant"
        writeRegID(&body, offset: 200, id: "*OSTA UDF Compliant")
        // Logical Volume Contents Use (offset 232, 16 bytes long_ad) — points to FSD
        // long_ad: length(4) + lb_num(4) + partition(2) + impl_use(6)
        writeUInt32(&body, offset: 232, value: UInt32(sectorSize)) // extent length
        writeUInt32(&body, offset: 236, value: fsdLocation) // logical block number
        // partition reference number = 0 (at offset 240, UInt16) — already zero
        // Map Table Length (offset 248, UInt32)
        writeUInt32(&body, offset: 248, value: 6)
        // Number of Partition Maps (offset 252, UInt32)
        writeUInt32(&body, offset: 252, value: 1)
        // Partition Map (offset 376+) — Type 1 partition map, 6 bytes
        // Type (1 byte) = 1, Length (1 byte) = 6, Vol Seq Num (2 bytes) = 1, Partition Num (2 bytes) = 0
        body[376] = 1 // type 1
        body[377] = 6 // length
        writeUInt16(&body, offset: 378, value: 1) // volume sequence number
        // partition number = 0 (already zero)
        let tag = descriptorTag(tagID: 6, location: location, data: body)
        return tag + body
    }

    // MARK: - Unallocated Space Descriptor

    public static func unallocatedSpaceDescriptor(location: UInt32) -> Data {
        var body = Data(count: sectorSize - 16)
        writeUInt32(&body, offset: 0, value: 3) // VDS Number
        writeUInt32(&body, offset: 4, value: 0) // Number of Allocation Descriptors
        let tag = descriptorTag(tagID: 7, location: location, data: body)
        return tag + body
    }

    // MARK: - Terminating Descriptor

    public static func terminatingDescriptor(location: UInt32) -> Data {
        let body = Data(count: sectorSize - 16)
        let tag = descriptorTag(tagID: 8, location: location, data: body)
        return tag + body
    }

    // MARK: - File Set Descriptor

    public static func fileSetDescriptor(
        location: UInt32,
        rootICBLocation: UInt32
    ) -> Data {
        var body = Data(count: sectorSize - 16)
        // Recording Date/Time (offset 0, 12 bytes) — leave zero
        // Interchange Level (offset 12, UInt16) = 3
        writeUInt16(&body, offset: 12, value: 3)
        // Maximum Interchange Level (offset 14, UInt16) = 3
        writeUInt16(&body, offset: 14, value: 3)
        // Character Set List (offset 16, UInt32) = 1
        writeUInt32(&body, offset: 16, value: 1)
        // Maximum Character Set List (offset 20, UInt32) = 1
        writeUInt32(&body, offset: 20, value: 1)
        // File Set Number (offset 24) = 0
        // File Set Descriptor Number (offset 28) = 0
        // Logical Volume Identifier Character Set (offset 32, 64 bytes charspec)
        writeCharSpec(&body, offset: 32)
        // Logical Volume Identifier (offset 96, 128 bytes dstring)
        writeDString(&body, offset: 96, value: "DVD_VIDEO", length: 128)
        // File Set Character Set (offset 224, 64 bytes charspec)
        writeCharSpec(&body, offset: 224)
        // File Set Identifier (offset 288, 32 bytes dstring)
        writeDString(&body, offset: 288, value: "DVD_VIDEO", length: 32)
        // Root Directory ICB (offset 384, 16 bytes long_ad)
        writeUInt32(&body, offset: 384, value: UInt32(sectorSize)) // extent length
        writeUInt32(&body, offset: 388, value: rootICBLocation) // logical block number
        // partition ref = 0
        // Domain Identifier (offset 400, 32 bytes regid)
        writeRegID(&body, offset: 400, id: "*OSTA UDF Compliant")
        let tag = descriptorTag(tagID: 256, location: location, data: body)
        return tag + body
    }

    // MARK: - File Entry (ICB)

    /// Build a File Entry for a directory.
    public static func directoryFileEntry(
        location: UInt32,
        dataLength: UInt32,
        allocDescriptor: Data
    ) -> Data {
        var body = Data(count: sectorSize - 16)
        // ICB Tag (offset 0, 20 bytes)
        // Prior Recorded Number of Direct Entries (offset 0) = 0
        // Strategy Type (offset 4, UInt16) = 4
        writeUInt16(&body, offset: 4, value: 4)
        // Strategy Parameter (offset 6, 2 bytes) = 0
        // Maximum Number of Entries (offset 8, UInt16) = 1
        writeUInt16(&body, offset: 8, value: 1)
        // File Type (offset 11, UInt8) = 4 (directory)
        body[11] = 4
        // ICB flags (offset 18, UInt16) = 0 (short_ad)
        // UID (offset 20, UInt32) = 0
        // GID (offset 24, UInt32) = 0
        // Permissions (offset 28, UInt32) — read/exec for all
        writeUInt32(&body, offset: 28, value: 0x14A5)
        // File Link Count (offset 32, UInt16) = 1
        writeUInt16(&body, offset: 32, value: 1)
        // Record Format (offset 34) = 0
        // Record Display Attributes (offset 35) = 0
        // Record Length (offset 36) = 0
        // Information Length (offset 40, UInt64) = dataLength (directory listing size)
        writeUInt64(&body, offset: 40, value: UInt64(dataLength))
        // Logical Blocks Recorded (offset 48, UInt64)
        let blocksRecorded = (UInt64(dataLength) + UInt64(sectorSize) - 1) / UInt64(sectorSize)
        writeUInt64(&body, offset: 48, value: blocksRecorded)
        // Implementation Identifier (offset 80, 32 bytes regid)
        writeRegID(&body, offset: 80, id: "*DVDPlaybackCore")
        // Unique ID (offset 112, UInt64) = 0
        // Length of Extended Attributes (offset 120, UInt32) = 0
        // Length of Allocation Descriptors (offset 124, UInt32)
        writeUInt32(&body, offset: 124, value: UInt32(allocDescriptor.count))
        // Allocation descriptors start at offset 128
        body.replaceSubrange(128..<(128 + allocDescriptor.count), with: allocDescriptor)
        let tag = descriptorTag(tagID: 261, location: location, data: body)
        return tag + body
    }

    /// Build a File Entry for a file.
    public static func fileFileEntry(
        location: UInt32,
        fileSize: UInt64,
        allocDescriptor: Data
    ) -> Data {
        var body = Data(count: sectorSize - 16)
        // ICB Tag
        writeUInt16(&body, offset: 4, value: 4) // strategy type
        writeUInt16(&body, offset: 8, value: 1) // max entries
        body[11] = 5 // file type = 5 (regular file)
        // Permissions
        writeUInt32(&body, offset: 28, value: 0x14A5)
        // File Link Count
        writeUInt16(&body, offset: 32, value: 1)
        // Information Length
        writeUInt64(&body, offset: 40, value: fileSize)
        // Logical Blocks Recorded
        let blocksRecorded = (fileSize + UInt64(sectorSize) - 1) / UInt64(sectorSize)
        writeUInt64(&body, offset: 48, value: blocksRecorded)
        // Implementation Identifier
        writeRegID(&body, offset: 80, id: "*DVDPlaybackCore")
        // Length of Allocation Descriptors
        writeUInt32(&body, offset: 124, value: UInt32(allocDescriptor.count))
        body.replaceSubrange(128..<(128 + allocDescriptor.count), with: allocDescriptor)
        let tag = descriptorTag(tagID: 261, location: location, data: body)
        return tag + body
    }

    // MARK: - File Identifier Descriptor

    /// Build a File Identifier Descriptor.
    /// - Parameters:
    ///   - parentEntry: If true, this is the parent ".." entry (name is empty, bit 3 set)
    ///   - name: File/directory name (empty for parent entry)
    ///   - isDirectory: Whether this FID references a directory
    ///   - icbLocation: Partition-relative sector of the referenced File Entry
    public static func fileIdentifierDescriptor(
        location: UInt32,
        parentEntry: Bool = false,
        name: String = "",
        isDirectory: Bool = false,
        icbLocation: UInt32
    ) -> Data {
        // Encode name as d-characters (CS0: first byte = 8 for 1-byte chars)
        let nameBytes: Data
        if parentEntry || name.isEmpty {
            nameBytes = Data()
        } else {
            var nb = Data([8]) // CS0 compression ID
            nb.append(name.data(using: .ascii) ?? Data())
            nameBytes = nb
        }

        let nameLength = UInt8(nameBytes.count)
        // FID fixed part is 38 bytes, then name, then padding to 4-byte boundary
        let fidLength = 38 + Int(nameLength)
        let paddedLength = (fidLength + 3) & ~3

        var body = Data(count: paddedLength - 16)
        // File Version Number (offset 0, UInt16) = 1
        writeUInt16(&body, offset: 0, value: 1)
        // File Characteristics (offset 2, UInt8)
        var characteristics: UInt8 = 0
        if isDirectory { characteristics |= 0x02 }
        if parentEntry { characteristics |= 0x08 }
        body[2] = characteristics
        // Length of File Identifier (offset 3, UInt8)
        body[3] = nameLength
        // ICB (offset 4, 16 bytes long_ad) — location of the File Entry
        writeUInt32(&body, offset: 4, value: UInt32(sectorSize)) // extent length
        writeUInt32(&body, offset: 8, value: icbLocation) // logical block number
        // partition ref = 0
        // Length of Implementation Use (offset 20, UInt16) = 0
        // File Identifier starts at offset 22
        if !nameBytes.isEmpty {
            body.replaceSubrange(22..<(22 + nameBytes.count), with: nameBytes)
        }

        let tag = descriptorTag(tagID: 257, location: location, data: body)
        return tag + body
    }

    // MARK: - Short Allocation Descriptor

    /// Build a short_ad (8 bytes): extent length + position (partition-relative sector).
    public static func shortAD(length: UInt32, position: UInt32) -> Data {
        var d = Data(count: 8)
        writeUInt32(&d, offset: 0, value: length)
        writeUInt32(&d, offset: 4, value: position)
        return d
    }

    // MARK: - CRC-CCITT (UDF)

    /// CRC-CCITT as used in UDF descriptor tags.
    public static func crcCCITT(_ data: Data) -> UInt16 {
        // UDF uses CRC-CCITT with polynomial 0x11021, init 0
        var crc: UInt16 = 0
        for byte in data {
            crc = crcTable[Int((crc >> 8) ^ UInt16(byte))] ^ (crc << 8)
        }
        return crc
    }

    // MARK: - Binary Write Helpers

    static func writeUInt16(_ data: inout Data, offset: Int, value: UInt16) {
        data[offset] = UInt8(value & 0xFF)
        data[offset + 1] = UInt8(value >> 8)
    }

    static func writeUInt32(_ data: inout Data, offset: Int, value: UInt32) {
        data[offset] = UInt8(value & 0xFF)
        data[offset + 1] = UInt8((value >> 8) & 0xFF)
        data[offset + 2] = UInt8((value >> 16) & 0xFF)
        data[offset + 3] = UInt8(value >> 24)
    }

    static func writeUInt64(_ data: inout Data, offset: Int, value: UInt64) {
        for i in 0..<8 {
            data[offset + i] = UInt8((value >> (i * 8)) & 0xFF)
        }
    }

    /// Write a UDF d-string: CS0 compressed string with length byte at end of field.
    static func writeDString(_ data: inout Data, offset: Int, value: String, length: Int) {
        guard !value.isEmpty else { return }
        let ascii = Array(value.prefix(length - 2).data(using: .ascii) ?? Data())
        data[offset] = 8 // CS0 compression ID
        for (i, byte) in ascii.enumerated() {
            data[offset + 1 + i] = byte
        }
        // Last byte of the field = length of the d-string content (compression ID + chars)
        data[offset + length - 1] = UInt8(1 + ascii.count)
    }

    /// Write a UDF Character Set specification (OSTA CS0).
    static func writeCharSpec(_ data: inout Data, offset: Int) {
        data[offset] = 0 // CS0
        let id = "OSTA Compressed Unicode"
        let bytes = Array(id.data(using: .ascii)!)
        for (i, b) in bytes.enumerated() {
            data[offset + 1 + i] = b
        }
    }

    /// Write a UDF regid (Entity Identifier, 32 bytes).
    static func writeRegID(_ data: inout Data, offset: Int, id: String) {
        // Flags (1 byte) = 0
        // Identifier (23 bytes)
        let ascii = Array(id.prefix(23).data(using: .ascii) ?? Data())
        for (i, b) in ascii.enumerated() {
            data[offset + 1 + i] = b
        }
        // Identifier Suffix (8 bytes) — leave zero
    }

    // MARK: - CRC Table

    /// Pre-computed CRC-CCITT lookup table (polynomial 0x11021).
    private static let crcTable: [UInt16] = {
        var table = [UInt16](repeating: 0, count: 256)
        for i in 0..<256 {
            var crc = UInt16(i) << 8
            for _ in 0..<8 {
                if crc & 0x8000 != 0 {
                    crc = (crc << 1) ^ 0x1021
                } else {
                    crc <<= 1
                }
            }
            table[i] = crc
        }
        return table
    }()
}
