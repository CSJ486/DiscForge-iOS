import Foundation

/// A file scheduled for placement on the disc. Reference type: the image writer assigns
/// `dataStartLba` after the plan was created and the same object is shared by several lists.
final class PlannedFile {
    let file: DiscFile
    let isoName: String
    let jolietName: String
    let rockRidgeName: String
    var dataStartLba: Int
    let sectorCount: Int

    init(
        file: DiscFile,
        isoName: String,
        jolietName: String,
        rockRidgeName: String,
        dataStartLba: Int = 0,
        sectorCount: Int
    ) {
        self.file = file
        self.isoName = isoName
        self.jolietName = jolietName
        self.rockRidgeName = rockRidgeName
        self.dataStartLba = dataStartLba
        self.sectorCount = sectorCount
    }
}

/// A directory scheduled for placement on the disc (identity semantics, like the Kotlin class).
final class PlannedDir {
    let folder: DiscFolder
    let parent: PlannedDir?
    let dirNumber: Int
    let isoName: String
    let jolietName: String
    let rockRidgeName: String
    var subDirs: [PlannedDir]
    var files: [PlannedFile]
    var isoDirLba: Int
    var isoDirBytes: Int
    var jolietDirLba: Int
    var jolietDirBytes: Int
    var udfFeRelLba: Int
    var udfFidRelLba: Int
    var udfFidBytes: Int
    var udfUniqueId: Int

    init(
        folder: DiscFolder,
        parent: PlannedDir?,
        dirNumber: Int,
        isoName: String,
        jolietName: String,
        rockRidgeName: String,
        subDirs: [PlannedDir] = [],
        files: [PlannedFile] = [],
        isoDirLba: Int = 0,
        isoDirBytes: Int = 0,
        jolietDirLba: Int = 0,
        jolietDirBytes: Int = 0,
        udfFeRelLba: Int = 0,
        udfFidRelLba: Int = 0,
        udfFidBytes: Int = 0,
        udfUniqueId: Int = 0
    ) {
        self.folder = folder
        self.parent = parent
        self.dirNumber = dirNumber
        self.isoName = isoName
        self.jolietName = jolietName
        self.rockRidgeName = rockRidgeName
        self.subDirs = subDirs
        self.files = files
        self.isoDirLba = isoDirLba
        self.isoDirBytes = isoDirBytes
        self.jolietDirLba = jolietDirLba
        self.jolietDirBytes = jolietDirBytes
        self.udfFeRelLba = udfFeRelLba
        self.udfFidRelLba = udfFidRelLba
        self.udfFidBytes = udfFidBytes
        self.udfUniqueId = udfUniqueId
    }
}

/// Stable sort by a String key compared like Kotlin's `String.compareTo` (UTF-16 code units).
private func isoStableSortedByKey<T>(_ items: [T], key: (T) -> String) -> [T] {
    let decorated = items.enumerated().map { (index: $0.offset, element: $0.element, key: key($0.element)) }
    let sorted = decorated.sorted { lhs, rhs in
        let c = lhs.key.utf16CompareTo(rhs.key)
        if c != 0 { return c < 0 }
        return lhs.index < rhs.index
    }
    return sorted.map { $0.element }
}

/// Kotlin `String.take(n)` counted in UTF-16 units.
private func isoTakeUtf16(_ text: String, _ n: Int) -> String {
    if text.utf16.count <= n { return text }
    return String(decoding: Array(text.utf16.prefix(max(n, 0))), as: UTF16.self)
}

/// Kotlin `String.ifBlank { default }`.
private func isoIfBlank(_ text: String, _ defaultValue: String) -> String {
    return text.isBlank ? defaultValue : text
}

enum Iso9660DirectoryBuilder {

    private enum DirChildItem {
        case dir(PlannedDir, sortKey: String)
        case file(PlannedFile, sortKey: String)

        var sortKey: String {
            switch self {
            case .dir(_, let key): return key
            case .file(_, let key): return key
            }
        }
    }

    static let MAX_EXTENT_BYTES: Int = 0xFFFFF800 // 4 GiB - 2048 (sector aligned)

    static func buildPathTables(allDirsBfs: [PlannedDir], isJoliet: Bool) -> (first: [UInt8], second: [UInt8]) {
        var little = [UInt8]()
        var big = [UInt8]()

        var orderedDirs: [PlannedDir]
        if !isJoliet {
            orderedDirs = allDirsBfs
        } else {
            orderedDirs = []
            var queue = [PlannedDir]()
            if let first = allDirsBfs.first {
                queue.append(first)
                var head = 0
                while head < queue.count {
                    let cur = queue[head]
                    head += 1
                    orderedDirs.append(cur)
                    for sub in isoStableSortedByKey(cur.subDirs, key: { $0.jolietName }) {
                        queue.append(sub)
                    }
                }
            }
        }

        var dirNumMap: [ObjectIdentifier: Int] = [:]
        for (index, d) in orderedDirs.enumerated() {
            dirNumMap[ObjectIdentifier(d)] = index + 1
        }

        for dir in orderedDirs {
            let idBytes: [UInt8]
            if dir.parent == nil {
                idBytes = [0x00]
            } else if isJoliet {
                idBytes = BinaryPrimitives.encodeUtf16BE(dir.jolietName)
            } else {
                idBytes = BinaryPrimitives.encodeAscii(dir.isoName)
            }
            let len = min(idBytes.count, 255)
            let lba = isJoliet ? dir.jolietDirLba : dir.isoDirLba
            var parentNum = 1
            if let parent = dir.parent {
                parentNum = dirNumMap[ObjectIdentifier(parent)] ?? 1
            }

            // L-Path record
            little.append(UInt8(truncatingIfNeeded: len))
            little.append(0)
            var lbaLe = [UInt8](repeating: 0, count: 4)
            BinaryPrimitives.putU32LE(buf: &lbaLe, offset: 0, value: lba)
            little.append(contentsOf: lbaLe)
            var parLe = [UInt8](repeating: 0, count: 2)
            BinaryPrimitives.putU16LE(buf: &parLe, offset: 0, value: parentNum)
            little.append(contentsOf: parLe)
            little.append(contentsOf: idBytes[0..<len])
            if len % 2 == 1 { little.append(0) }

            // M-Path record
            big.append(UInt8(truncatingIfNeeded: len))
            big.append(0)
            var lbaBe = [UInt8](repeating: 0, count: 4)
            BinaryPrimitives.putU32BE(buf: &lbaBe, offset: 0, value: lba)
            big.append(contentsOf: lbaBe)
            var parBe = [UInt8](repeating: 0, count: 2)
            BinaryPrimitives.putU16BE(buf: &parBe, offset: 0, value: parentNum)
            big.append(contentsOf: parBe)
            big.append(contentsOf: idBytes[0..<len])
            if len % 2 == 1 { big.append(0) }
        }

        return (little, big)
    }

    static func buildDirectoryBytes(
        dir: PlannedDir,
        isJoliet: Bool,
        includeRockRidge: Bool,
        allowsMultiExtent: Bool,
        isRoot: Bool
    ) -> [UInt8] {
        var out = [UInt8]()

        func ensureSectorFit(_ recordLen: Int) {
            let posInSector = out.count % BinaryPrimitives.SECTOR_SIZE
            if posInSector + recordLen > BinaryPrimitives.SECTOR_SIZE {
                let pad = BinaryPrimitives.SECTOR_SIZE - posInSector
                out.append(contentsOf: [UInt8](repeating: 0, count: pad))
            }
        }

        let selfLba = isJoliet ? dir.jolietDirLba : dir.isoDirLba
        let selfSize = isJoliet ? dir.jolietDirBytes : dir.isoDirBytes
        let parentDir = dir.parent ?? dir
        let parentLba = isJoliet ? parentDir.jolietDirLba : parentDir.isoDirLba
        let parentSize = isJoliet ? parentDir.jolietDirBytes : parentDir.isoDirBytes

        // "." entry
        var dotSusp = [UInt8]()
        if !isJoliet && includeRockRidge {
            dotSusp = buildSuspEntries(
                isRootDot: isRoot,
                isDir: true,
                name: nil,
                timestampMillis: dir.folder.modifiedAtMillis
            )
        }
        let dotRec = createDirectoryRecord(
            identifier: [0x00],
            extentLba: selfLba,
            dataLength: selfSize,
            isDir: true,
            isMultiExtentNonFinal: false,
            timestampMillis: dir.folder.modifiedAtMillis,
            suspBytes: dotSusp
        )
        ensureSectorFit(dotRec.count)
        out.append(contentsOf: dotRec)

        // ".." entry
        var dotDotSusp = [UInt8]()
        if !isJoliet && includeRockRidge {
            dotDotSusp = buildSuspEntries(
                isRootDot: false,
                isDir: true,
                name: nil,
                timestampMillis: parentDir.folder.modifiedAtMillis
            )
        }
        let dotDotRec = createDirectoryRecord(
            identifier: [0x01],
            extentLba: parentLba,
            dataLength: parentSize,
            isDir: true,
            isMultiExtentNonFinal: false,
            timestampMillis: parentDir.folder.modifiedAtMillis,
            suspBytes: dotDotSusp
        )
        ensureSectorFit(dotDotRec.count)
        out.append(contentsOf: dotDotRec)

        // Combine subdirs and files sorted by encoded identifier
        var items = [DirChildItem]()
        for sub in dir.subDirs {
            let key = isJoliet ? sub.jolietName : sub.isoName
            items.append(.dir(sub, sortKey: key))
        }
        for f in dir.files {
            let key = isJoliet ? f.jolietName : f.isoName
            items.append(.file(f, sortKey: key))
        }
        let sortedItems = isoStableSortedByKey(items, key: { $0.sortKey })

        for item in sortedItems {
            switch item {
            case .dir(let sub, _):
                let idBytes = isJoliet
                    ? BinaryPrimitives.encodeUtf16BE(sub.jolietName)
                    : BinaryPrimitives.encodeAscii(sub.isoName)
                var susp = [UInt8]()
                if !isJoliet && includeRockRidge {
                    susp = buildSuspEntries(
                        isRootDot: false,
                        isDir: true,
                        name: sub.rockRidgeName,
                        timestampMillis: sub.folder.modifiedAtMillis
                    )
                }
                let rec = createDirectoryRecord(
                    identifier: idBytes,
                    extentLba: isJoliet ? sub.jolietDirLba : sub.isoDirLba,
                    dataLength: isJoliet ? sub.jolietDirBytes : sub.isoDirBytes,
                    isDir: true,
                    isMultiExtentNonFinal: false,
                    timestampMillis: sub.folder.modifiedAtMillis,
                    suspBytes: susp
                )
                ensureSectorFit(rec.count)
                out.append(contentsOf: rec)

            case .file(let pf, _):
                let baseId = isJoliet
                    ? BinaryPrimitives.encodeUtf16BE("\(pf.jolietName);1")
                    : BinaryPrimitives.encodeAscii("\(pf.isoName);1")
                let totalSize = pf.file.source.sizeBytes
                var susp = [UInt8]()
                if !isJoliet && includeRockRidge {
                    susp = buildSuspEntries(
                        isRootDot: false,
                        isDir: false,
                        name: pf.rockRidgeName,
                        timestampMillis: pf.file.modifiedAtMillis
                    )
                }

                if totalSize == 0 {
                    let rec = createDirectoryRecord(
                        identifier: baseId,
                        extentLba: 0,
                        dataLength: 0,
                        isDir: false,
                        isMultiExtentNonFinal: false,
                        timestampMillis: pf.file.modifiedAtMillis,
                        suspBytes: susp
                    )
                    ensureSectorFit(rec.count)
                    out.append(contentsOf: rec)
                } else if !allowsMultiExtent || totalSize <= MAX_EXTENT_BYTES {
                    let rec = createDirectoryRecord(
                        identifier: baseId,
                        extentLba: pf.dataStartLba,
                        dataLength: totalSize,
                        isDir: false,
                        isMultiExtentNonFinal: false,
                        timestampMillis: pf.file.modifiedAtMillis,
                        suspBytes: susp
                    )
                    ensureSectorFit(rec.count)
                    out.append(contentsOf: rec)
                } else {
                    // ISO 9660 Level 3 multi-extent split
                    var remaining = totalSize
                    var currentLba = pf.dataStartLba
                    var first = true
                    while remaining > 0 {
                        let chunkLen = min(remaining, MAX_EXTENT_BYTES)
                        let nonFinal = remaining > MAX_EXTENT_BYTES
                        let rec = createDirectoryRecord(
                            identifier: baseId,
                            extentLba: currentLba,
                            dataLength: chunkLen,
                            isDir: false,
                            isMultiExtentNonFinal: nonFinal,
                            timestampMillis: pf.file.modifiedAtMillis,
                            suspBytes: first ? susp : []
                        )
                        ensureSectorFit(rec.count)
                        out.append(contentsOf: rec)
                        remaining -= chunkLen
                        currentLba += (chunkLen + BinaryPrimitives.SECTOR_SIZE - 1) / BinaryPrimitives.SECTOR_SIZE
                        first = false
                    }
                }
            }
        }

        // Pad final sector
        let rem = out.count % BinaryPrimitives.SECTOR_SIZE
        if rem != 0 {
            out.append(contentsOf: [UInt8](repeating: 0, count: BinaryPrimitives.SECTOR_SIZE - rem))
        } else if out.isEmpty {
            out.append(contentsOf: [UInt8](repeating: 0, count: BinaryPrimitives.SECTOR_SIZE))
        }
        return out
    }

    private static func createDirectoryRecord(
        identifier: [UInt8],
        extentLba: Int,
        dataLength: Int,
        isDir: Bool,
        isMultiExtentNonFinal: Bool,
        timestampMillis: Int,
        suspBytes: [UInt8]
    ) -> [UInt8] {
        let idLen = min(identifier.count, 220)
        let padAfterId = idLen % 2 == 0 ? 1 : 0
        let baseLen = 33 + idLen + padAfterId
        let maxSusp = (254 - baseLen).coerceAtLeast(0)
        let clippedSuspLen = min(suspBytes.count, maxSusp)
        var totalLen = baseLen + clippedSuspLen
        if totalLen % 2 == 1 { totalLen += 1 }

        var rec = [UInt8](repeating: 0, count: totalLen)
        rec[0] = UInt8(truncatingIfNeeded: totalLen)
        rec[1] = 0 // Extended attribute record length
        BinaryPrimitives.putBoth32(buf: &rec, offset: 2, value: extentLba)
        BinaryPrimitives.putBoth32(buf: &rec, offset: 10, value: dataLength)
        BinaryPrimitives.putIso7DateTime(buf: &rec, offset: 18, millis: timestampMillis)
        var flags = isDir ? 0x02 : 0x00
        if isMultiExtentNonFinal { flags |= 0x80 }
        rec[25] = UInt8(truncatingIfNeeded: flags)
        rec[26] = 0 // File unit size
        rec[27] = 0 // Interleave gap size
        BinaryPrimitives.putBoth16(buf: &rec, offset: 28, value: 1) // Volume sequence number
        rec[32] = UInt8(truncatingIfNeeded: idLen)
        if idLen > 0 {
            rec.copyBytes(from: identifier, sourceOffset: 0, destOffset: 33, length: idLen)
        }
        if clippedSuspLen > 0 {
            rec.copyBytes(from: suspBytes, sourceOffset: 0, destOffset: baseLen, length: clippedSuspLen)
        }
        return rec
    }

    private static func buildSuspEntries(
        isRootDot: Bool,
        isDir: Bool,
        name: String?,
        timestampMillis: Int
    ) -> [UInt8] {
        var out = [UInt8]()
        if isRootDot {
            // SP (System Use Sharing Protocol Indicator) 7 bytes
            out.append(contentsOf: [UInt8(ascii: "S"), UInt8(ascii: "P"), 7, 1, 0xBE, 0xEF, 0])
        }
        // PX (POSIX file attributes) 44 bytes (SUSP 1.12 / RRIP 1.12)
        var px = [UInt8](repeating: 0, count: 44)
        px[0] = UInt8(ascii: "P")
        px[1] = UInt8(ascii: "X")
        px[2] = 44
        px[3] = 1
        let mode = isDir ? 0x41ED : 0x81A4 // drwxr-xr-x or -rw-r--r--
        BinaryPrimitives.putBoth32(buf: &px, offset: 4, value: mode)
        BinaryPrimitives.putBoth32(buf: &px, offset: 12, value: isDir ? 2 : 1) // st_nlink
        BinaryPrimitives.putBoth32(buf: &px, offset: 20, value: 0) // uid
        BinaryPrimitives.putBoth32(buf: &px, offset: 28, value: 0) // gid
        BinaryPrimitives.putBoth32(buf: &px, offset: 36, value: 1) // serial
        out.append(contentsOf: px)

        // NM (Alternate Name) if provided and fits cleanly
        if let name = name, !name.isEmpty {
            let utf8 = Array(name.utf8)
            let maxNameBytes = 160
            let clipped = Array(utf8.prefix(min(utf8.count, maxNameBytes)))
            let nmLen = 5 + clipped.count
            var nm = [UInt8](repeating: 0, count: nmLen)
            nm[0] = UInt8(ascii: "N")
            nm[1] = UInt8(ascii: "M")
            nm[2] = UInt8(truncatingIfNeeded: nmLen)
            nm[3] = 1
            nm[4] = 0 // flags
            if !clipped.isEmpty {
                nm.copyBytes(from: clipped, sourceOffset: 0, destOffset: 5, length: clipped.count)
            }
            out.append(contentsOf: nm)
        }

        // TF (Timestamps - Modify) 12 bytes
        var tf = [UInt8](repeating: 0, count: 12)
        tf[0] = UInt8(ascii: "T")
        tf[1] = UInt8(ascii: "F")
        tf[2] = 12
        tf[3] = 1
        tf[4] = 0x02 // Modify bit
        BinaryPrimitives.putIso7DateTime(buf: &tf, offset: 5, millis: timestampMillis)
        out.append(contentsOf: tf)

        return out
    }

    static func buildVolumeDescriptor(
        type: Int,
        metadata: DiscMetadata,
        totalSectors: Int,
        pathTableBytes: Int,
        lPathLba: Int,
        mPathLba: Int,
        rootDirLba: Int,
        rootDirBytes: Int,
        isJoliet: Bool,
        copyProtectionEnabled: Bool = false
    ) -> [UInt8] {
        var sec = [UInt8](repeating: 0, count: BinaryPrimitives.SECTOR_SIZE)
        sec[0] = UInt8(truncatingIfNeeded: type)
        BinaryPrimitives.putAsciiPadded(buf: &sec, offset: 1, length: 5, text: "CD001", padByte: 0x20)
        sec[6] = 1 // Volume descriptor version
        sec[7] = 0

        if isJoliet {
            BinaryPrimitives.putJolietPadded(buf: &sec, offset: 8, length: 32, text: isoIfBlank(metadata.systemId, "IOS DISCFORGE"))
            BinaryPrimitives.putJolietPadded(buf: &sec, offset: 40, length: 32, text: isoIfBlank(isoTakeUtf16(metadata.volumeLabel, 16), "DISCFORGE"))
            // Escape sequence for Joliet UCS-2 Level 3: %/E
            sec[88] = 0x25
            sec[89] = 0x2F
            sec[90] = 0x45
        } else {
            BinaryPrimitives.putAsciiPadded(buf: &sec, offset: 8, length: 32, text: isoIfBlank(metadata.systemId.uppercased(), "IOS_DISCFORGE"))
            BinaryPrimitives.putAsciiPadded(buf: &sec, offset: 40, length: 32, text: isoIfBlank(isoTakeUtf16(metadata.volumeLabel.uppercased(), 32), "DISCFORGE"))
        }

        BinaryPrimitives.putBoth32(buf: &sec, offset: 80, value: totalSectors)
        BinaryPrimitives.putBoth16(buf: &sec, offset: 120, value: 1) // Volume set size
        BinaryPrimitives.putBoth16(buf: &sec, offset: 124, value: 1) // Volume sequence number
        BinaryPrimitives.putBoth16(buf: &sec, offset: 128, value: BinaryPrimitives.SECTOR_SIZE) // Logical block size
        BinaryPrimitives.putBoth32(buf: &sec, offset: 132, value: pathTableBytes)
        BinaryPrimitives.putU32LE(buf: &sec, offset: 140, value: lPathLba)
        BinaryPrimitives.putU32BE(buf: &sec, offset: 148, value: mPathLba)

        // Root directory record (34 bytes at offset 156)
        let rootRec = createDirectoryRecord(
            identifier: [0x00],
            extentLba: rootDirLba,
            dataLength: rootDirBytes,
            isDir: true,
            isMultiExtentNonFinal: false,
            timestampMillis: metadata.creationTimestampMillis,
            suspBytes: []
        )
        sec.copyBytes(from: rootRec, sourceOffset: 0, destOffset: 156, length: min(rootRec.count, 34))

        if isJoliet {
            BinaryPrimitives.putJolietPadded(buf: &sec, offset: 190, length: 128, text: isoIfBlank(metadata.volumeLabel, "DISCFORGE"))
            BinaryPrimitives.putJolietPadded(buf: &sec, offset: 318, length: 128, text: metadata.publisherId)
            BinaryPrimitives.putJolietPadded(buf: &sec, offset: 446, length: 128, text: metadata.publisherId)
            BinaryPrimitives.putJolietPadded(buf: &sec, offset: 574, length: 128, text: isoIfBlank(metadata.applicationId, "DISCFORGE"))
            BinaryPrimitives.putJolietPadded(buf: &sec, offset: 702, length: 36, text: copyProtectionEnabled ? "COPY_PROTECTED;1" : "")
            BinaryPrimitives.putJolietPadded(buf: &sec, offset: 739, length: 36, text: copyProtectionEnabled ? "ANTI_COPY_FLAG" : "")
            BinaryPrimitives.putJolietPadded(buf: &sec, offset: 776, length: 36, text: "")
        } else {
            BinaryPrimitives.putAsciiPadded(buf: &sec, offset: 190, length: 128, text: isoIfBlank(metadata.volumeLabel.uppercased(), "DISCFORGE"))
            BinaryPrimitives.putAsciiPadded(buf: &sec, offset: 318, length: 128, text: metadata.publisherId.uppercased())
            BinaryPrimitives.putAsciiPadded(buf: &sec, offset: 446, length: 128, text: metadata.publisherId.uppercased())
            BinaryPrimitives.putAsciiPadded(buf: &sec, offset: 574, length: 128, text: isoIfBlank(metadata.applicationId.uppercased(), "DISCFORGE"))
            sec.fill(0x20, from: 702, to: 813) // Copyright / Abstract / Bibliographic File IDs
            if copyProtectionEnabled {
                BinaryPrimitives.putAsciiPadded(buf: &sec, offset: 702, length: 37, text: "COPY_PROTECTED_MEDIA;1")
                BinaryPrimitives.putAsciiPadded(buf: &sec, offset: 739, length: 37, text: "ANTI_COPY_PROTECTED")
            }
        }

        BinaryPrimitives.putIso17DateTime(buf: &sec, offset: 813, millis: metadata.creationTimestampMillis)
        BinaryPrimitives.putIso17DateTime(buf: &sec, offset: 830, millis: metadata.creationTimestampMillis)
        sec.fill(UInt8(ascii: "0"), from: 847, to: 863) // Expiration unspecified (ECMA-119)
        sec[863] = 0
        BinaryPrimitives.putIso17DateTime(buf: &sec, offset: 864, millis: metadata.creationTimestampMillis)
        sec[881] = 1 // File structure version
        return sec
    }

    static func buildTerminatorDescriptor() -> [UInt8] {
        var sec = [UInt8](repeating: 0, count: BinaryPrimitives.SECTOR_SIZE)
        sec[0] = 255
        BinaryPrimitives.putAsciiPadded(buf: &sec, offset: 1, length: 5, text: "CD001", padByte: 0x20)
        sec[6] = 1
        return sec
    }

    static func buildElToritoBootRecord(bootCatalogLba: Int) -> [UInt8] {
        var sec = [UInt8](repeating: 0, count: BinaryPrimitives.SECTOR_SIZE)
        sec[0] = 0
        BinaryPrimitives.putAsciiPadded(buf: &sec, offset: 1, length: 5, text: "CD001", padByte: 0x20)
        sec[6] = 1
        BinaryPrimitives.putAsciiPadded(buf: &sec, offset: 7, length: 32, text: "EL TORITO SPECIFICATION", padByte: 0x00)
        BinaryPrimitives.putU32LE(buf: &sec, offset: 71, value: bootCatalogLba)
        return sec
    }

    static func resolveCatalogSectorCount(bootConfig: BootConfig) -> Int {
        if let fixed = bootConfig.emulationType.fixedSectors {
            return fixed
        }
        if bootConfig.platform == .efi {
            let secs = (bootConfig.bootImageSize + 511) / 512
            return (1...65535).contains(secs) ? secs : 0
        }
        return bootConfig.sectorsToLoad.coerceIn(1, 65535)
    }

    static func resolveSecondaryEfiSectorCount(efiImageSize: Int) -> Int {
        let secs = (efiImageSize + 511) / 512
        return (1...65535).contains(secs) ? secs : 0
    }

    static func buildElToritoBootCatalog(
        bootConfig: BootConfig,
        bootImageLba: Int,
        efiBootImageLba: Int = 0,
        systemTypeByte: Int = 0
    ) -> [UInt8] {
        var sec = [UInt8](repeating: 0, count: BinaryPrimitives.SECTOR_SIZE)
        // Validation Entry (32 bytes at offset 0)
        sec[0] = 0x01 // Header ID
        sec[1] = UInt8(truncatingIfNeeded: bootConfig.platform.code)
        BinaryPrimitives.putAsciiPadded(buf: &sec, offset: 4, length: 24, text: "DISCFORGE", padByte: 0x00)
        sec[30] = 0x55
        sec[31] = 0xAA
        var sum = 0
        for i in stride(from: 0, to: 32, by: 2) where i != 28 {
            sum += BinaryPrimitives.getU16LE(buf: sec, offset: i)
        }
        let checksum = (-sum) & 0xFFFF
        BinaryPrimitives.putU16LE(buf: &sec, offset: 28, value: checksum)

        // Initial / Default Entry (32 bytes at offset 32)
        sec[32] = 0x88 // Bootable
        sec[33] = UInt8(truncatingIfNeeded: bootConfig.emulationType.code)
        let loadSeg = bootConfig.platform == .efi ? 0 : bootConfig.loadSegment
        BinaryPrimitives.putU16LE(buf: &sec, offset: 34, value: loadSeg & 0xFFFF)
        sec[36] = UInt8(truncatingIfNeeded: systemTypeByte & 0xFF)
        let sectorCount = resolveCatalogSectorCount(bootConfig: bootConfig)
        BinaryPrimitives.putU16LE(buf: &sec, offset: 38, value: sectorCount)
        BinaryPrimitives.putU32LE(buf: &sec, offset: 40, value: bootImageLba)

        // Optional UEFI Section Header + Section Entry (Dual BIOS + UEFI boot)
        if bootConfig.secondaryEfiSource != nil && efiBootImageLba > 0 {
            // Section Header Entry at offset 64
            sec[64] = 0x91 // Final Section Header
            sec[65] = UInt8(truncatingIfNeeded: BootPlatform.efi.code)
            BinaryPrimitives.putU16LE(buf: &sec, offset: 66, value: 1) // 1 Section Entry follows
            BinaryPrimitives.putAsciiPadded(buf: &sec, offset: 68, length: 28, text: "DISCFORGE EFI", padByte: 0x00)

            // Section Entry at offset 96
            sec[96] = 0x88 // Bootable
            sec[97] = UInt8(truncatingIfNeeded: BootEmulationType.noEmulation.code)
            BinaryPrimitives.putU16LE(buf: &sec, offset: 98, value: 0) // Load Segment (0 for UEFI)
            sec[100] = 0
            let efiSecCount = resolveSecondaryEfiSectorCount(efiImageSize: bootConfig.secondaryEfiSize)
            BinaryPrimitives.putU16LE(buf: &sec, offset: 102, value: efiSecCount)
            BinaryPrimitives.putU32LE(buf: &sec, offset: 104, value: efiBootImageLba)
        }

        return sec
    }

    static func patchBootInfoTableSector(
        sector0: inout [UInt8],
        pvdLba: Int = 16,
        bootImageLba: Int,
        bootImageLength: Int,
        checksumFromByte64: Int
    ) {
        if sector0.count < 64 { return }
        sector0.fill(0, from: 8, to: 64)
        BinaryPrimitives.putU32LE(buf: &sector0, offset: 8, value: pvdLba)
        BinaryPrimitives.putU32LE(buf: &sector0, offset: 12, value: bootImageLba)
        BinaryPrimitives.putU32LE(buf: &sector0, offset: 16, value: bootImageLength)
        BinaryPrimitives.putU32LE(buf: &sector0, offset: 20, value: checksumFromByte64 & 0xFFFFFFFF)
    }
}
