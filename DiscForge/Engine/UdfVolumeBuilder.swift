import Foundation

/// Kotlin `String.hashCode()` (31 * h + utf16 unit, 32-bit wrap-around).
private func udfJavaStringHash(_ text: String) -> Int32 {
    var h: Int32 = 0
    for unit in text.utf16 {
        h = h &* 31 &+ Int32(unit)
    }
    return h
}

private func udfIfBlank(_ text: String, _ defaultValue: String) -> String {
    return text.isBlank ? defaultValue : text
}

enum UdfVolumeBuilder {

    private static let MAX_SHORT_AD_BYTES = 0x3FFFF800

    private static func descVersion(for revision: UdfRevision) -> Int {
        return revision.code >= 0x0200 ? 3 : 2
    }

    private static func revisionSuffix(_ revision: UdfRevision, osClass: UInt8) -> [UInt8] {
        return [
            UInt8(truncatingIfNeeded: revision.code & 0xFF),
            UInt8(truncatingIfNeeded: (revision.code >> 8) & 0xFF),
            osClass, 0x00, 0x00, 0x00, 0x00, 0x00
        ]
    }

    static func buildVrsSectors(revision: UdfRevision) -> [[UInt8]] {
        var bea = [UInt8](repeating: 0, count: BinaryPrimitives.SECTOR_SIZE)
        bea[0] = 0
        BinaryPrimitives.putAsciiPadded(buf: &bea, offset: 1, length: 5, text: "BEA01", padByte: 0x20)
        bea[6] = 1

        var nsr = [UInt8](repeating: 0, count: BinaryPrimitives.SECTOR_SIZE)
        nsr[0] = 0
        BinaryPrimitives.putAsciiPadded(buf: &nsr, offset: 1, length: 5, text: revision.nsrDescriptor, padByte: 0x20)
        nsr[6] = 1

        var tea = [UInt8](repeating: 0, count: BinaryPrimitives.SECTOR_SIZE)
        tea[0] = 0
        BinaryPrimitives.putAsciiPadded(buf: &tea, offset: 1, length: 5, text: "TEA01", padByte: 0x20)
        tea[6] = 1

        return [bea, nsr, tea]
    }

    static func buildVolumeDescriptorSequence(
        baseLba: Int,
        revision: UdfRevision,
        metadata: DiscMetadata,
        partitionStartLba: Int,
        partitionLengthSectors: Int,
        lvidLba: Int
    ) -> [UInt8] {
        var out = [UInt8]()
        let descVersion = Self.descVersion(for: revision)
        let revSuffix = revisionSuffix(revision, osClass: 0x00)
        let udfSuffix = revisionSuffix(revision, osClass: 0x02) // OS Class 2 (UNIX)
        let volSetId = String(format: "%08XDISCFORGE", UInt32(truncatingIfNeeded: metadata.creationTimestampMillis & 0xFFFFFFFF))
        let label = udfIfBlank(metadata.volumeLabel, "DISCFORGE")
        let sector = BinaryPrimitives.SECTOR_SIZE

        // 0: Primary Volume Descriptor (Tag 1)
        var pvd = [UInt8](repeating: 0, count: sector)
        BinaryPrimitives.putU32LE(buf: &pvd, offset: 16, value: 1) // Volume Descriptor Sequence Number
        BinaryPrimitives.putU32LE(buf: &pvd, offset: 20, value: 0) // Primary Volume Descriptor Number
        BinaryPrimitives.putUdfDString(buf: &pvd, offset: 24, fieldLen: 32, text: label)
        BinaryPrimitives.putU16LE(buf: &pvd, offset: 56, value: 1) // Volume Sequence Number
        BinaryPrimitives.putU16LE(buf: &pvd, offset: 58, value: 1) // Maximum Volume Sequence Number
        BinaryPrimitives.putU16LE(buf: &pvd, offset: 60, value: 2) // Interchange Level
        BinaryPrimitives.putU16LE(buf: &pvd, offset: 62, value: 3) // Maximum Interchange Level
        BinaryPrimitives.putU32LE(buf: &pvd, offset: 64, value: 1) // Character Set List
        BinaryPrimitives.putU32LE(buf: &pvd, offset: 68, value: 1) // Maximum Character Set List
        BinaryPrimitives.putUdfDString(buf: &pvd, offset: 72, fieldLen: 128, text: volSetId)
        // Descriptor Character Set (CS0)
        pvd[200] = 0
        BinaryPrimitives.putAsciiPadded(buf: &pvd, offset: 201, length: 63, text: "OSTA Compressed Unicode", padByte: 0x00)
        // Explanatory Character Set (CS0)
        pvd[264] = 0
        BinaryPrimitives.putAsciiPadded(buf: &pvd, offset: 265, length: 63, text: "OSTA Compressed Unicode", padByte: 0x00)
        BinaryPrimitives.putUdfEntityId(buf: &pvd, offset: 344, flags: 0, identifier: "*DiscForge UDF", suffixBytes: udfSuffix)
        BinaryPrimitives.putUdfTimestamp(buf: &pvd, offset: 376, millis: metadata.creationTimestampMillis)
        pvd[488] = 0 // Flags
        BinaryPrimitives.writeUdfDescriptorTag(buf: &pvd, offset: 0, tagId: 1, descriptorVersion: descVersion, tagSerialNumber: 1, tagLocationLba: baseLba + 0, totalDescriptorLength: 512)
        out.append(contentsOf: pvd)

        // 1: Implementation Use Volume Descriptor (Tag 4)
        var iuvd = [UInt8](repeating: 0, count: sector)
        BinaryPrimitives.putU32LE(buf: &iuvd, offset: 16, value: 2)
        BinaryPrimitives.putUdfEntityId(buf: &iuvd, offset: 20, flags: 0, identifier: "*UDF LV Info", suffixBytes: revSuffix)
        iuvd[52] = 0
        BinaryPrimitives.putAsciiPadded(buf: &iuvd, offset: 53, length: 63, text: "OSTA Compressed Unicode", padByte: 0x00)
        BinaryPrimitives.putUdfDString(buf: &iuvd, offset: 116, fieldLen: 128, text: label)
        BinaryPrimitives.putUdfDString(buf: &iuvd, offset: 244, fieldLen: 36, text: udfIfBlank(metadata.applicationId, "DiscForge"))
        BinaryPrimitives.putUdfDString(buf: &iuvd, offset: 280, fieldLen: 36, text: metadata.publisherId)
        BinaryPrimitives.putUdfEntityId(buf: &iuvd, offset: 388, flags: 0, identifier: "*DiscForge UDF", suffixBytes: udfSuffix)
        BinaryPrimitives.writeUdfDescriptorTag(buf: &iuvd, offset: 0, tagId: 4, descriptorVersion: descVersion, tagSerialNumber: 1, tagLocationLba: baseLba + 1, totalDescriptorLength: 512)
        out.append(contentsOf: iuvd)

        // 2: Partition Descriptor (Tag 5)
        var pd = [UInt8](repeating: 0, count: sector)
        BinaryPrimitives.putU32LE(buf: &pd, offset: 16, value: 3) // VDS Number
        BinaryPrimitives.putU16LE(buf: &pd, offset: 20, value: 1) // Partition Flags (Allocated)
        BinaryPrimitives.putU16LE(buf: &pd, offset: 22, value: 0) // Partition Number 0
        let nsrId = "+NSR0" + (revision.code >= 0x0200 ? "3" : "2")
        BinaryPrimitives.putUdfEntityId(buf: &pd, offset: 24, flags: 0, identifier: nsrId, suffixBytes: [UInt8](repeating: 0, count: 8))
        BinaryPrimitives.putU32LE(buf: &pd, offset: 184, value: 1) // Access Type: Read-Only
        BinaryPrimitives.putU32LE(buf: &pd, offset: 188, value: partitionStartLba)
        BinaryPrimitives.putU32LE(buf: &pd, offset: 192, value: partitionLengthSectors)
        BinaryPrimitives.putUdfEntityId(buf: &pd, offset: 196, flags: 0, identifier: "*DiscForge UDF", suffixBytes: udfSuffix)
        BinaryPrimitives.writeUdfDescriptorTag(buf: &pd, offset: 0, tagId: 5, descriptorVersion: descVersion, tagSerialNumber: 1, tagLocationLba: baseLba + 2, totalDescriptorLength: 512)
        out.append(contentsOf: pd)

        // 3: Logical Volume Descriptor (Tag 6)
        var lvd = [UInt8](repeating: 0, count: sector)
        BinaryPrimitives.putU32LE(buf: &lvd, offset: 16, value: 4)
        lvd[20] = 0
        BinaryPrimitives.putAsciiPadded(buf: &lvd, offset: 21, length: 63, text: "OSTA Compressed Unicode", padByte: 0x00)
        BinaryPrimitives.putUdfDString(buf: &lvd, offset: 84, fieldLen: 128, text: label)
        BinaryPrimitives.putU32LE(buf: &lvd, offset: 212, value: sector) // Logical Block Size
        BinaryPrimitives.putUdfEntityId(buf: &lvd, offset: 216, flags: 0, identifier: "*OSTA UDF Compliant", suffixBytes: revSuffix)
        // Logical Volume Contents Use (FSD LongAD: length=2048, lba=0, part=0)
        BinaryPrimitives.putU32LE(buf: &lvd, offset: 248, value: sector)
        BinaryPrimitives.putU32LE(buf: &lvd, offset: 252, value: 0) // Partition-relative LBA 0
        BinaryPrimitives.putU16LE(buf: &lvd, offset: 256, value: 0) // Partition 0
        BinaryPrimitives.putU32LE(buf: &lvd, offset: 264, value: 6) // Map Table Length (1 Type 1 map = 6 bytes)
        BinaryPrimitives.putU32LE(buf: &lvd, offset: 268, value: 1) // Number of Partition Maps
        BinaryPrimitives.putUdfEntityId(buf: &lvd, offset: 272, flags: 0, identifier: "*DiscForge UDF", suffixBytes: udfSuffix)
        // Integrity Sequence Extent (8 bytes at 432)
        BinaryPrimitives.putU32LE(buf: &lvd, offset: 432, value: 2 * sector)
        BinaryPrimitives.putU32LE(buf: &lvd, offset: 436, value: lvidLba)
        // Partition Map 0: Type 1 (6 bytes at offset 440)
        lvd[440] = 1
        lvd[441] = 6
        BinaryPrimitives.putU16LE(buf: &lvd, offset: 442, value: 1) // Volume Sequence Number
        BinaryPrimitives.putU16LE(buf: &lvd, offset: 444, value: 0) // Partition Number 0
        BinaryPrimitives.writeUdfDescriptorTag(buf: &lvd, offset: 0, tagId: 6, descriptorVersion: descVersion, tagSerialNumber: 1, tagLocationLba: baseLba + 3, totalDescriptorLength: 446)
        out.append(contentsOf: lvd)

        // 4: Unallocated Space Descriptor (Tag 7)
        var usd = [UInt8](repeating: 0, count: sector)
        BinaryPrimitives.putU32LE(buf: &usd, offset: 16, value: 5)
        BinaryPrimitives.putU32LE(buf: &usd, offset: 20, value: 0)
        BinaryPrimitives.writeUdfDescriptorTag(buf: &usd, offset: 0, tagId: 7, descriptorVersion: descVersion, tagSerialNumber: 1, tagLocationLba: baseLba + 4, totalDescriptorLength: 24)
        out.append(contentsOf: usd)

        // 5: Terminating Descriptor (Tag 8)
        out.append(contentsOf: buildTerminatingDescriptor(lba: baseLba + 5, descVersion: descVersion))

        // Pad remaining 10 sectors to make a clean 16-sector VDS
        out.append(contentsOf: [UInt8](repeating: 0, count: 10 * sector))
        return out
    }

    static func buildLvidSectors(
        lvidLba: Int,
        revision: UdfRevision,
        metadata: DiscMetadata,
        fileCount: Int,
        dirCount: Int,
        nextUniqueId: Int,
        partitionLengthSectors: Int
    ) -> [UInt8] {
        let descVersion = Self.descVersion(for: revision)
        var out = [UInt8]()
        var lvid = [UInt8](repeating: 0, count: BinaryPrimitives.SECTOR_SIZE)
        BinaryPrimitives.putUdfTimestamp(buf: &lvid, offset: 16, millis: metadata.creationTimestampMillis)
        BinaryPrimitives.putU32LE(buf: &lvid, offset: 28, value: 1) // Integrity Type = 1 (Closed)
        // Logical Volume Contents Use (32 bytes at 40): UniqueID (8 bytes)
        BinaryPrimitives.putU64LE(buf: &lvid, offset: 40, value: nextUniqueId)
        BinaryPrimitives.putU32LE(buf: &lvid, offset: 72, value: 1) // Number of Partitions
        BinaryPrimitives.putU32LE(buf: &lvid, offset: 76, value: 46) // Length of Implementation Use
        BinaryPrimitives.putU32LE(buf: &lvid, offset: 80, value: 0) // Free Space Table (0 for read-only)
        BinaryPrimitives.putU32LE(buf: &lvid, offset: 84, value: partitionLengthSectors) // Size Table
        // Implementation Use (46 bytes at 88)
        BinaryPrimitives.putUdfEntityId(buf: &lvid, offset: 88, flags: 0, identifier: "*DiscForge UDF", suffixBytes: [UInt8](repeating: 0, count: 8))
        BinaryPrimitives.putU32LE(buf: &lvid, offset: 120, value: fileCount)
        BinaryPrimitives.putU32LE(buf: &lvid, offset: 124, value: dirCount)
        BinaryPrimitives.putU16LE(buf: &lvid, offset: 128, value: revision.code) // Min UDF Read Revision
        BinaryPrimitives.putU16LE(buf: &lvid, offset: 130, value: revision.code) // Min UDF Write Revision
        BinaryPrimitives.putU16LE(buf: &lvid, offset: 132, value: revision.code) // Max UDF Write Revision
        BinaryPrimitives.writeUdfDescriptorTag(buf: &lvid, offset: 0, tagId: 9, descriptorVersion: descVersion, tagSerialNumber: 1, tagLocationLba: lvidLba, totalDescriptorLength: 134)
        out.append(contentsOf: lvid)
        out.append(contentsOf: buildTerminatingDescriptor(lba: lvidLba + 1, descVersion: descVersion))
        return out
    }

    static func buildAvdpSector(
        avdpLba: Int,
        revision: UdfRevision,
        mainVdsLba: Int,
        reserveVdsLba: Int
    ) -> [UInt8] {
        let descVersion = Self.descVersion(for: revision)
        var avdp = [UInt8](repeating: 0, count: BinaryPrimitives.SECTOR_SIZE)
        // Main VDS Extent (length = 16 * 2048)
        BinaryPrimitives.putU32LE(buf: &avdp, offset: 16, value: 16 * BinaryPrimitives.SECTOR_SIZE)
        BinaryPrimitives.putU32LE(buf: &avdp, offset: 20, value: mainVdsLba)
        // Reserve VDS Extent
        BinaryPrimitives.putU32LE(buf: &avdp, offset: 24, value: 16 * BinaryPrimitives.SECTOR_SIZE)
        BinaryPrimitives.putU32LE(buf: &avdp, offset: 28, value: reserveVdsLba)
        BinaryPrimitives.writeUdfDescriptorTag(buf: &avdp, offset: 0, tagId: 2, descriptorVersion: descVersion, tagSerialNumber: 1, tagLocationLba: avdpLba, totalDescriptorLength: 512)
        return avdp
    }

    static func buildFileSetDescriptor(
        revision: UdfRevision,
        metadata: DiscMetadata,
        rootDirFeRelLba: Int
    ) -> [UInt8] {
        let descVersion = Self.descVersion(for: revision)
        let revSuffix = revisionSuffix(revision, osClass: 0x00)
        var out = [UInt8]()
        var fsd = [UInt8](repeating: 0, count: BinaryPrimitives.SECTOR_SIZE)
        let label = udfIfBlank(metadata.volumeLabel, "DISCFORGE")
        BinaryPrimitives.putUdfTimestamp(buf: &fsd, offset: 16, millis: metadata.creationTimestampMillis)
        BinaryPrimitives.putU16LE(buf: &fsd, offset: 28, value: 3) // Interchange Level
        BinaryPrimitives.putU16LE(buf: &fsd, offset: 30, value: 3) // Max Interchange Level
        BinaryPrimitives.putU32LE(buf: &fsd, offset: 32, value: 1) // Character Set List
        BinaryPrimitives.putU32LE(buf: &fsd, offset: 36, value: 1) // Max Character Set List
        BinaryPrimitives.putU32LE(buf: &fsd, offset: 40, value: 0) // File Set Number
        BinaryPrimitives.putU32LE(buf: &fsd, offset: 44, value: 0) // File Set Descriptor Number
        fsd[48] = 0
        BinaryPrimitives.putAsciiPadded(buf: &fsd, offset: 49, length: 63, text: "OSTA Compressed Unicode", padByte: 0x00)
        BinaryPrimitives.putUdfDString(buf: &fsd, offset: 112, fieldLen: 128, text: label)
        fsd[240] = 0
        BinaryPrimitives.putAsciiPadded(buf: &fsd, offset: 241, length: 63, text: "OSTA Compressed Unicode", padByte: 0x00)
        BinaryPrimitives.putUdfDString(buf: &fsd, offset: 304, fieldLen: 32, text: label)
        BinaryPrimitives.putUdfDString(buf: &fsd, offset: 336, fieldLen: 32, text: "DISCFORGE")
        BinaryPrimitives.putUdfDString(buf: &fsd, offset: 368, fieldLen: 32, text: "")
        // Root Directory ICB (LongAD at offset 400: 16 bytes)
        BinaryPrimitives.putU32LE(buf: &fsd, offset: 400, value: BinaryPrimitives.SECTOR_SIZE)
        BinaryPrimitives.putU32LE(buf: &fsd, offset: 404, value: rootDirFeRelLba)
        BinaryPrimitives.putU16LE(buf: &fsd, offset: 408, value: 0) // Partition 0
        BinaryPrimitives.putUdfEntityId(buf: &fsd, offset: 416, flags: 0, identifier: "*OSTA UDF Compliant", suffixBytes: revSuffix)
        BinaryPrimitives.writeUdfDescriptorTag(buf: &fsd, offset: 0, tagId: 256, descriptorVersion: descVersion, tagSerialNumber: 1, tagLocationLba: 0, totalDescriptorLength: 512)
        out.append(contentsOf: fsd)
        out.append(contentsOf: buildTerminatingDescriptor(lba: 1, descVersion: descVersion))
        return out
    }

    static func buildDirectoryFids(dir: PlannedDir, revision: UdfRevision) -> [UInt8] {
        let descVersion = Self.descVersion(for: revision)
        var out = [UInt8]()
        let parentRelLba = dir.parent?.udfFeRelLba ?? dir.udfFeRelLba

        // Parent entry (characteristics = 0x0A: Directory + Parent)
        out.append(contentsOf: buildSingleFid(
            tagLocationRelLba: dir.udfFidRelLba + (out.count / BinaryPrimitives.SECTOR_SIZE),
            descVersion: descVersion,
            characteristics: 0x0A,
            fileIdBytes: [],
            icbExtentRelLba: parentRelLba,
            uniqueId: dir.parent?.udfUniqueId ?? 0
        ))

        for sub in dir.subDirs {
            let idBytes = BinaryPrimitives.encodeUdfCs0Identifier(text: sub.folder.name)
            out.append(contentsOf: buildSingleFid(
                tagLocationRelLba: dir.udfFidRelLba + (out.count / BinaryPrimitives.SECTOR_SIZE),
                descVersion: descVersion,
                characteristics: 0x02, // Directory
                fileIdBytes: idBytes,
                icbExtentRelLba: sub.udfFeRelLba,
                uniqueId: sub.udfUniqueId
            ))
        }

        for (idx, pf) in dir.files.enumerated() {
            let idBytes = BinaryPrimitives.encodeUdfCs0Identifier(text: pf.file.name)
            out.append(contentsOf: buildSingleFid(
                tagLocationRelLba: dir.udfFidRelLba + (out.count / BinaryPrimitives.SECTOR_SIZE),
                descVersion: descVersion,
                characteristics: 0x00, // File
                fileIdBytes: idBytes,
                icbExtentRelLba: dir.udfFeRelLba + 1 + idx, // placeholder overridden by caller
                uniqueId: Int(udfJavaStringHash(pf.file.id)) & 0x7FFFFFFF
            ))
        }

        return out
    }

    static func buildDirectoryFidsWithExactIcb(
        dir: PlannedDir,
        fileIcbMap: [String: (first: Int, second: Int)],
        revision: UdfRevision
    ) -> [UInt8] {
        let descVersion = Self.descVersion(for: revision)
        var out = [UInt8]()
        let parentRelLba = dir.parent?.udfFeRelLba ?? dir.udfFeRelLba

        out.append(contentsOf: buildSingleFid(
            tagLocationRelLba: dir.udfFidRelLba + (out.count / BinaryPrimitives.SECTOR_SIZE),
            descVersion: descVersion,
            characteristics: 0x0A,
            fileIdBytes: [],
            icbExtentRelLba: parentRelLba,
            uniqueId: dir.parent?.udfUniqueId ?? 0
        ))

        for sub in dir.subDirs {
            let idBytes = BinaryPrimitives.encodeUdfCs0Identifier(text: sub.folder.name)
            out.append(contentsOf: buildSingleFid(
                tagLocationRelLba: dir.udfFidRelLba + (out.count / BinaryPrimitives.SECTOR_SIZE),
                descVersion: descVersion,
                characteristics: 0x02,
                fileIdBytes: idBytes,
                icbExtentRelLba: sub.udfFeRelLba,
                uniqueId: sub.udfUniqueId
            ))
        }

        for pf in dir.files {
            let idBytes = BinaryPrimitives.encodeUdfCs0Identifier(text: pf.file.name)
            let entry = fileIcbMap[pf.file.id] ?? (first: 0, second: 16)
            out.append(contentsOf: buildSingleFid(
                tagLocationRelLba: dir.udfFidRelLba + (out.count / BinaryPrimitives.SECTOR_SIZE),
                descVersion: descVersion,
                characteristics: 0x00,
                fileIdBytes: idBytes,
                icbExtentRelLba: entry.first,
                uniqueId: entry.second
            ))
        }
        return out
    }

    private static func buildSingleFid(
        tagLocationRelLba: Int,
        descVersion: Int,
        characteristics: Int,
        fileIdBytes: [UInt8],
        icbExtentRelLba: Int,
        uniqueId: Int
    ) -> [UInt8] {
        let rawLen = 38 + fileIdBytes.count
        let paddedLen = (rawLen + 3) & ~3
        var fid = [UInt8](repeating: 0, count: paddedLen)
        BinaryPrimitives.putU16LE(buf: &fid, offset: 16, value: 1) // File Version Number
        fid[18] = UInt8(truncatingIfNeeded: characteristics)
        fid[19] = UInt8(truncatingIfNeeded: fileIdBytes.count)
        // ICB LongAD (16 bytes at 20)
        BinaryPrimitives.putU32LE(buf: &fid, offset: 20, value: BinaryPrimitives.SECTOR_SIZE)
        BinaryPrimitives.putU32LE(buf: &fid, offset: 24, value: icbExtentRelLba)
        BinaryPrimitives.putU16LE(buf: &fid, offset: 28, value: 0) // Partition 0
        BinaryPrimitives.putU64LE(buf: &fid, offset: 32, value: uniqueId) // Impl Use / UniqueID hint
        BinaryPrimitives.putU16LE(buf: &fid, offset: 36, value: 0) // Length of Implementation Use = 0
        if !fileIdBytes.isEmpty {
            fid.copyBytes(from: fileIdBytes, sourceOffset: 0, destOffset: 38, length: fileIdBytes.count)
        }
        BinaryPrimitives.writeUdfDescriptorTag(buf: &fid, offset: 0, tagId: 257, descriptorVersion: descVersion, tagSerialNumber: 1, tagLocationLba: tagLocationRelLba, totalDescriptorLength: paddedLen)
        return fid
    }

    static func buildFileEntrySector(
        feRelLba: Int,
        revision: UdfRevision,
        isDirectory: Bool,
        informationLength: Int,
        logicalBlocksRecorded: Int,
        linkCount: Int,
        timestampMillis: Int,
        uniqueId: Int,
        dataStartRelLba: Int,
        useExtendedEntry: Bool
    ) -> [UInt8] {
        let descVersion = Self.descVersion(for: revision)
        var sec = [UInt8](repeating: 0, count: BinaryPrimitives.SECTOR_SIZE)

        // Short Allocation Descriptors for extent(s)
        var adBytes = [UInt8]()
        if informationLength > 0 {
            var remaining = informationLength
            var curRelLba = dataStartRelLba
            while remaining > 0 {
                let chunk = min(remaining, MAX_SHORT_AD_BYTES)
                var ad = [UInt8](repeating: 0, count: 8)
                BinaryPrimitives.putU32LE(buf: &ad, offset: 0, value: chunk)
                BinaryPrimitives.putU32LE(buf: &ad, offset: 4, value: curRelLba)
                adBytes.append(contentsOf: ad)
                remaining -= chunk
                curRelLba += (chunk + BinaryPrimitives.SECTOR_SIZE - 1) / BinaryPrimitives.SECTOR_SIZE
            }
        }

        // ICB Tag (20 bytes at offset 16)
        BinaryPrimitives.putU32LE(buf: &sec, offset: 16, value: 0) // Prior Recorded Direct Entries
        BinaryPrimitives.putU16LE(buf: &sec, offset: 20, value: 4) // Strategy Type 4
        BinaryPrimitives.putU16LE(buf: &sec, offset: 22, value: 0) // Strategy Parameter
        BinaryPrimitives.putU16LE(buf: &sec, offset: 24, value: 1) // Maximum Number of Entries
        sec[27] = isDirectory ? 4 : 5 // File Type: 4 = Directory, 5 = Random-access byte sequence
        BinaryPrimitives.putU16LE(buf: &sec, offset: 34, value: 0) // Flags: 0 = Short Allocation Descriptors

        BinaryPrimitives.putU32LE(buf: &sec, offset: 36, value: 0) // UID
        BinaryPrimitives.putU32LE(buf: &sec, offset: 40, value: 0) // GID
        BinaryPrimitives.putU32LE(buf: &sec, offset: 44, value: isDirectory ? 0x14A5 : 0x1084) // Permissions
        BinaryPrimitives.putU16LE(buf: &sec, offset: 48, value: linkCount)
        sec[50] = 0 // Record Format
        sec[51] = 0 // Record Display Attributes
        BinaryPrimitives.putU32LE(buf: &sec, offset: 52, value: 0) // Record Length
        BinaryPrimitives.putU64LE(buf: &sec, offset: 56, value: informationLength)

        if useExtendedEntry {
            // Tag 266 (Extended File Entry) layout
            BinaryPrimitives.putU64LE(buf: &sec, offset: 64, value: informationLength) // Object Size
            BinaryPrimitives.putU64LE(buf: &sec, offset: 72, value: logicalBlocksRecorded)
            BinaryPrimitives.putUdfTimestamp(buf: &sec, offset: 80, millis: timestampMillis) // Access
            BinaryPrimitives.putUdfTimestamp(buf: &sec, offset: 92, millis: timestampMillis) // Modification
            BinaryPrimitives.putUdfTimestamp(buf: &sec, offset: 104, millis: timestampMillis) // Creation
            BinaryPrimitives.putUdfTimestamp(buf: &sec, offset: 116, millis: timestampMillis) // Attribute
            BinaryPrimitives.putU32LE(buf: &sec, offset: 128, value: 1) // Checkpoint
            // Implementation ID at 152 (32 bytes)
            BinaryPrimitives.putUdfEntityId(buf: &sec, offset: 152, flags: 0, identifier: "*DiscForge UDF", suffixBytes: [UInt8](repeating: 0, count: 8))
            BinaryPrimitives.putU64LE(buf: &sec, offset: 184, value: uniqueId)
            BinaryPrimitives.putU32LE(buf: &sec, offset: 192, value: 0) // Length of Extended Attributes
            BinaryPrimitives.putU32LE(buf: &sec, offset: 196, value: adBytes.count) // Length of Allocation Descriptors
            let totalLen = 216 + adBytes.count
            if totalLen <= BinaryPrimitives.SECTOR_SIZE && !adBytes.isEmpty {
                sec.copyBytes(from: adBytes, sourceOffset: 0, destOffset: 216, length: adBytes.count)
            }
            BinaryPrimitives.writeUdfDescriptorTag(buf: &sec, offset: 0, tagId: 266, descriptorVersion: descVersion, tagSerialNumber: 1, tagLocationLba: feRelLba, totalDescriptorLength: min(totalLen, BinaryPrimitives.SECTOR_SIZE))
        } else {
            // Tag 261 (File Entry) layout
            BinaryPrimitives.putU64LE(buf: &sec, offset: 64, value: logicalBlocksRecorded)
            BinaryPrimitives.putUdfTimestamp(buf: &sec, offset: 72, millis: timestampMillis) // Access
            BinaryPrimitives.putUdfTimestamp(buf: &sec, offset: 84, millis: timestampMillis) // Modification
            BinaryPrimitives.putUdfTimestamp(buf: &sec, offset: 96, millis: timestampMillis) // Attribute
            BinaryPrimitives.putU32LE(buf: &sec, offset: 108, value: 1) // Checkpoint
            // Implementation ID at 128 (32 bytes)
            BinaryPrimitives.putUdfEntityId(buf: &sec, offset: 128, flags: 0, identifier: "*DiscForge UDF", suffixBytes: [UInt8](repeating: 0, count: 8))
            BinaryPrimitives.putU64LE(buf: &sec, offset: 160, value: uniqueId)
            BinaryPrimitives.putU32LE(buf: &sec, offset: 168, value: 0) // Length of Extended Attributes
            BinaryPrimitives.putU32LE(buf: &sec, offset: 172, value: adBytes.count) // Length of Allocation Descriptors
            let totalLen = 176 + adBytes.count
            if totalLen <= BinaryPrimitives.SECTOR_SIZE && !adBytes.isEmpty {
                sec.copyBytes(from: adBytes, sourceOffset: 0, destOffset: 176, length: adBytes.count)
            }
            BinaryPrimitives.writeUdfDescriptorTag(buf: &sec, offset: 0, tagId: 261, descriptorVersion: descVersion, tagSerialNumber: 1, tagLocationLba: feRelLba, totalDescriptorLength: min(totalLen, BinaryPrimitives.SECTOR_SIZE))
        }
        return sec
    }

    private static func buildTerminatingDescriptor(lba: Int, descVersion: Int) -> [UInt8] {
        var td = [UInt8](repeating: 0, count: BinaryPrimitives.SECTOR_SIZE)
        BinaryPrimitives.writeUdfDescriptorTag(buf: &td, offset: 0, tagId: 8, descriptorVersion: descVersion, tagSerialNumber: 1, tagLocationLba: lba, totalDescriptorLength: 512)
        return td
    }
}
