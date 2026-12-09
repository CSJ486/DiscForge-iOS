import Foundation

/// Buffers writes into large chunks before handing them to the underlying stream (Kotlin `BufferedOutputStream`).
private final class BufferedOutputByteStream: OutputByteStream {
    private let delegate: OutputByteStream
    private let capacity: Int
    private var buffer = [UInt8]()

    init(delegate: OutputByteStream, capacity: Int) {
        self.delegate = delegate
        self.capacity = capacity
        buffer.reserveCapacity(capacity)
    }

    func write(_ bytes: [UInt8]) throws {
        try write(bytes, offset: 0, length: bytes.count)
    }

    func write(_ bytes: [UInt8], offset: Int, length: Int) throws {
        if length <= 0 { return }
        if buffer.count + length > capacity {
            try drain()
        }
        if length >= capacity {
            try delegate.write(bytes, offset: offset, length: length)
        } else {
            buffer.append(contentsOf: bytes[offset..<(offset + length)])
        }
    }

    private func drain() throws {
        if !buffer.isEmpty {
            try delegate.write(buffer)
            buffer.removeAll(keepingCapacity: true)
        }
    }

    func flush() throws {
        try drain()
        try delegate.flush()
    }

    func close() throws {
        try flush()
    }
}

private func writerStableSorted<T>(_ items: [T], key: (T) -> String) -> [T] {
    let indexed = items.enumerated().map { (index: $0.offset, item: $0.element, key: key($0.element)) }
    let sorted = indexed.sorted { lhs, rhs in
        let cmp = lhs.key.utf16CompareTo(rhs.key)
        if cmp != 0 { return cmp < 0 }
        return lhs.index < rhs.index
    }
    return sorted.map { $0.item }
}

final class DiscImageWriterEngine {

    private let streamResolver: ContentStreamResolver
    private let SECTOR_SIZE = BinaryPrimitives.SECTOR_SIZE

    init(streamResolver: ContentStreamResolver) {
        self.streamResolver = streamResolver
    }

    /// Streams progress while the image is written. The stream finishes when the image is complete,
    /// and throws when writing fails; cancelling the consumer cancels the write.
    func writeImage(
        root: DiscFolder,
        fsConfig: FileSystemConfig,
        capacityConfig: DiscCapacityConfig,
        metadata: DiscMetadata,
        bootConfig: BootConfig,
        outputStream: OutputByteStream,
        cueOutputStream: OutputByteStream? = nil,
        binFilenameForCue: String = "disc_image.bin",
        customCueSheetText: String? = nil,
        audioCdMetadata: AudioCdDiscMetadata = AudioCdDiscMetadata(),
        trackMetadataMap: [String: AudioTrackMetadata] = [:],
        authoringMode: DiscAuthoringMode = .standardData
    ) -> AsyncThrowingStream<ImageCreationProgress, Error> {
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await self.runWrite(
                        root: root,
                        fsConfig: fsConfig,
                        capacityConfig: capacityConfig,
                        metadata: metadata,
                        bootConfig: bootConfig,
                        outputStream: outputStream,
                        cueOutputStream: cueOutputStream,
                        binFilenameForCue: binFilenameForCue,
                        customCueSheetText: customCueSheetText,
                        audioCdMetadata: audioCdMetadata,
                        trackMetadataMap: trackMetadataMap,
                        authoringMode: authoringMode,
                        emit: { continuation.yield($0) }
                    )
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func runWrite(
        root: DiscFolder,
        fsConfig: FileSystemConfig,
        capacityConfig: DiscCapacityConfig,
        metadata: DiscMetadata,
        bootConfig: BootConfig,
        outputStream: OutputByteStream,
        cueOutputStream: OutputByteStream?,
        binFilenameForCue: String,
        customCueSheetText: String?,
        audioCdMetadata: AudioCdDiscMetadata,
        trackMetadataMap: [String: AudioTrackMetadata],
        authoringMode: DiscAuthoringMode,
        emit: (ImageCreationProgress) -> Void
    ) async throws {
        let isBinCue = fsConfig.outputFormat == .binCue
        let bufferedOut = BufferedOutputByteStream(delegate: outputStream, capacity: 262_144)

        if isBinCue && capacityConfig.sectorMode == .audio2352 {
            try await writeAudioCd(
                root: root,
                fsConfig: fsConfig,
                metadata: metadata,
                bufferedOut: bufferedOut,
                cueOutputStream: cueOutputStream,
                binFilenameForCue: binFilenameForCue,
                customCueSheetText: customCueSheetText,
                audioCdMetadata: audioCdMetadata,
                trackMetadataMap: trackMetadataMap,
                authoringMode: authoringMode,
                emit: emit
            )
            return
        }

        var mixedDataRoot: DiscFolder? = nil
        var mixedAudioTracks = [DiscFile]()
        if isBinCue && authoringMode == .mixedAudioData {
            let part = AudioCdEngine.collectMixedDataAndAudio(root: root)
            mixedDataRoot = part.dataRoot
            mixedAudioTracks = part.audioTracks
        }
        let effectiveRoot = mixedDataRoot ?? root
        let hasMixedAudio = !mixedAudioTracks.isEmpty

        let physicalSectorSize = isBinCue ? 2352 : SECTOR_SIZE

        // 1. Build deterministic directory & file tree
        var allDirsBfs = [PlannedDir]()
        var allFiles = [PlannedFile]()
        var nextDirNum = 1
        var nextUniqueId = 16

        let rootPlanned = PlannedDir(
            folder: effectiveRoot,
            parent: nil,
            dirNumber: nextDirNum,
            isoName: "",
            jolietName: "",
            rockRidgeName: "",
            udfUniqueId: 0
        )
        nextDirNum += 1
        var queue = [PlannedDir]()
        queue.append(rootPlanned)
        allDirsBfs.append(rootPlanned)
        var queueHead = 0

        while queueHead < queue.count {
            let cur = queue[queueHead]
            queueHead += 1
            var usedIso = Set<String>()
            var usedJoliet = Set<String>()

            var subFolders = [DiscFolder]()
            var rawFiles = [DiscFile]()
            for child in cur.folder.children {
                switch child {
                case .folder(let f): subFolders.append(f)
                case .file(let f): rawFiles.append(f)
                }
            }
            let files = writerStableSorted(rawFiles, key: { $0.name.lowercased() })

            struct PendingSubDir {
                var folder: DiscFolder
                var isoName: String
                var jolietName: String
                var uniqueId: Int
            }
            var pendingSubDirs = [PendingSubDir]()
            for sub in subFolders {
                let baseIso = FilenameValidator.normalizeForPrimaryFs(name: sub.name, isDir: true, fsConfig: fsConfig)
                let uniqueIso = deduplicateName(
                    base: baseIso, used: &usedIso, isDir: true,
                    maxLen: fsConfig.isoLevel == .level1 ? 8 : 31
                )
                let baseJoliet = FilenameValidator.toJolietName(name: sub.name)
                let uniqueJoliet = deduplicateName(base: baseJoliet, used: &usedJoliet, isDir: true, maxLen: 64)
                pendingSubDirs.append(
                    PendingSubDir(folder: sub, isoName: uniqueIso, jolietName: uniqueJoliet, uniqueId: nextUniqueId)
                )
                nextUniqueId += 1
            }
            // ECMA-119 path table order: ascending by ASCII isoName per parent level
            let sortedSubDirs = writerStableSorted(pendingSubDirs, key: { $0.isoName })
            for child in sortedSubDirs {
                let assigned = PlannedDir(
                    folder: child.folder,
                    parent: cur,
                    dirNumber: nextDirNum,
                    isoName: child.isoName,
                    jolietName: child.jolietName,
                    rockRidgeName: child.folder.name,
                    udfUniqueId: child.uniqueId
                )
                nextDirNum += 1
                cur.subDirs.append(assigned)
                allDirsBfs.append(assigned)
                queue.append(assigned)
            }

            for file in files {
                let baseIso = FilenameValidator.normalizeForPrimaryFs(name: file.name, isDir: false, fsConfig: fsConfig)
                let uniqueIso = deduplicateName(
                    base: baseIso, used: &usedIso, isDir: false,
                    maxLen: fsConfig.isoLevel == .level1 ? 12 : 31
                )
                let baseJoliet = FilenameValidator.toJolietName(name: file.name)
                let uniqueJoliet = deduplicateName(base: baseJoliet, used: &usedJoliet, isDir: false, maxLen: 64)

                let size = file.source.sizeBytes
                let secCount = size == 0 ? 0 : (size + SECTOR_SIZE - 1) / SECTOR_SIZE
                let pf = PlannedFile(
                    file: file,
                    isoName: uniqueIso,
                    jolietName: uniqueJoliet,
                    rockRidgeName: file.name,
                    sectorCount: secCount
                )
                cur.files.append(pf)
                allFiles.append(pf)
            }
        }

        // 2. Plan LBA layout deterministically
        let usesIso = fsConfig.usesIso9660
        let usesJoliet = fsConfig.usesJoliet
        let usesUdf = fsConfig.usesUdf
        let usesBoot = usesIso && bootConfig.enabled && bootConfig.bootImageSource != nil
        let allowsMultiExtent = fsConfig.isoLevel.allowsMultiExtent
        let useExtendedUdfEntry = fsConfig.udfRevision.code >= 0x0250

        var vdCount = 0
        if usesIso {
            vdCount += 1
            if usesBoot { vdCount += 1 }
            if usesJoliet { vdCount += 1 }
            vdCount += 1
        }

        if usesIso {
            for dir in allDirsBfs.reversed() {
                let isoBytes = Iso9660DirectoryBuilder.buildDirectoryBytes(
                    dir: dir, isJoliet: false, includeRockRidge: fsConfig.includeRockRidge,
                    allowsMultiExtent: allowsMultiExtent, isRoot: dir.parent == nil
                )
                dir.isoDirBytes = isoBytes.count
            }
        }
        if usesJoliet {
            for dir in allDirsBfs.reversed() {
                let jolietBytes = Iso9660DirectoryBuilder.buildDirectoryBytes(
                    dir: dir, isJoliet: true, includeRockRidge: false,
                    allowsMultiExtent: allowsMultiExtent, isRoot: dir.parent == nil
                )
                dir.jolietDirBytes = jolietBytes.count
            }
        }

        var cursorLba = usesUdf ? 66 : (16 + vdCount)

        var lPathLba = 0
        var mPathLba = 0
        var pathTableBytes = 0
        var jLPathLba = 0
        var jMPathLba = 0
        var jPathTableBytes = 0
        var bootCatalogLba = 0
        var bootImageLba = 0
        let rawBootSectors = usesBoot ? ((bootConfig.bootImageSize + SECTOR_SIZE - 1) / SECTOR_SIZE).coerceAtLeast(1) : 0
        var canonicalMinBootSectors = 0
        if usesBoot {
            switch bootConfig.emulationType {
            case .floppy120: canonicalMinBootSectors = 600
            case .floppy144: canonicalMinBootSectors = 720
            case .floppy288: canonicalMinBootSectors = 1440
            default: canonicalMinBootSectors = 1
            }
        }
        let bootImageSectors = max(rawBootSectors, canonicalMinBootSectors)
        let usesSecondaryEfi = usesBoot && bootConfig.secondaryEfiSource != nil
        var efiBootImageLba = 0
        let efiBootImageSectors = usesSecondaryEfi
            ? ((bootConfig.secondaryEfiSize + SECTOR_SIZE - 1) / SECTOR_SIZE).coerceAtLeast(1)
            : 0

        if usesIso {
            let lBytes = Iso9660DirectoryBuilder.buildPathTables(allDirsBfs: allDirsBfs, isJoliet: false).first
            pathTableBytes = lBytes.count
            let ptSectors = ((pathTableBytes + SECTOR_SIZE - 1) / SECTOR_SIZE).coerceAtLeast(1)
            var neededIsoSectors = ptSectors * 2
            for dir in allDirsBfs { neededIsoSectors += (dir.isoDirBytes + SECTOR_SIZE - 1) / SECTOR_SIZE }
            var jptSec = 0
            if usesJoliet {
                let jl = Iso9660DirectoryBuilder.buildPathTables(allDirsBfs: allDirsBfs, isJoliet: true).first
                jPathTableBytes = jl.count
                jptSec = ((jPathTableBytes + SECTOR_SIZE - 1) / SECTOR_SIZE).coerceAtLeast(1)
                neededIsoSectors += jptSec * 2
                for dir in allDirsBfs { neededIsoSectors += (dir.jolietDirBytes + SECTOR_SIZE - 1) / SECTOR_SIZE }
            }
            if usesBoot { neededIsoSectors += 1 + bootImageSectors + efiBootImageSectors }

            if usesUdf && cursorLba + neededIsoSectors > 255 {
                cursorLba = 257
            }

            lPathLba = cursorLba
            cursorLba += ptSectors
            mPathLba = cursorLba
            cursorLba += ptSectors

            if usesJoliet {
                jLPathLba = cursorLba
                cursorLba += jptSec
                jMPathLba = cursorLba
                cursorLba += jptSec
            }

            if usesBoot {
                bootCatalogLba = cursorLba
                cursorLba += 1
                bootImageLba = cursorLba
                cursorLba += bootImageSectors
                if usesSecondaryEfi {
                    efiBootImageLba = cursorLba
                    cursorLba += efiBootImageSectors
                }
            }

            for dir in allDirsBfs {
                dir.isoDirLba = cursorLba
                cursorLba += ((dir.isoDirBytes + SECTOR_SIZE - 1) / SECTOR_SIZE).coerceAtLeast(1)
            }
            if usesJoliet {
                for dir in allDirsBfs {
                    dir.jolietDirLba = cursorLba
                    cursorLba += ((dir.jolietDirBytes + SECTOR_SIZE - 1) / SECTOR_SIZE).coerceAtLeast(1)
                }
            }
        }

        var partitionStartLba = 0
        var partitionLengthSectors = 0
        var fileUdfUniqueIdMap = [String: (first: Int, second: Int)]()

        if usesUdf {
            if cursorLba <= 256 { cursorLba = 257 }
            partitionStartLba = cursorLba
            var relCursor = 2

            for dir in allDirsBfs {
                dir.udfFeRelLba = relCursor
                relCursor += 1
                let sampleFids = UdfVolumeBuilder.buildDirectoryFids(dir: dir, revision: fsConfig.udfRevision)
                dir.udfFidBytes = sampleFids.count
                dir.udfFidRelLba = relCursor
                let fidSectors = ((sampleFids.count + SECTOR_SIZE - 1) / SECTOR_SIZE).coerceAtLeast(1)
                relCursor += fidSectors
            }

            for pf in allFiles {
                let uid = nextUniqueId
                nextUniqueId += 1
                fileUdfUniqueIdMap[pf.file.id] = (relCursor, uid)
                relCursor += 1
            }

            for pf in allFiles {
                if pf.sectorCount > 0 {
                    pf.dataStartLba = partitionStartLba + relCursor
                    relCursor += pf.sectorCount
                } else {
                    pf.dataStartLba = 0
                }
            }

            partitionLengthSectors = relCursor
            cursorLba = partitionStartLba + partitionLengthSectors
        } else {
            for pf in allFiles {
                if pf.sectorCount > 0 {
                    pf.dataStartLba = cursorLba
                    cursorLba += pf.sectorCount
                } else {
                    pf.dataStartLba = 0
                }
            }
        }

        let trailingAvdpNeeded = usesUdf
        let rawMinSectors = trailingAvdpNeeded ? cursorLba + 1 : cursorLba
        let minImageSectors = (!trailingAvdpNeeded && usesBoot) ? max(rawMinSectors + 16, 150) : rawMinSectors
        let dataTrackSectorsTarget: Int
        if hasMixedAudio {
            dataTrackSectorsTarget = max(minImageSectors, 300)
        } else if capacityConfig.fullCapacityPadding {
            dataTrackSectorsTarget = max(minImageSectors, capacityConfig.totalSectors)
        } else {
            dataTrackSectorsTarget = minImageSectors
        }
        let finalTotalSectors = dataTrackSectorsTarget
        var estMixedAudioSectors = 0
        if hasMixedAudio {
            estMixedAudioSectors = 150
            for t in mixedAudioTracks { estMixedAudioSectors += AudioCdEngine.estimateAudioCdTrackSectors(file: t) }
        }
        let totalOutputBytes = (finalTotalSectors + estMixedAudioSectors) * physicalSectorSize

        // 3. Stream sectors sequentially from LBA 0 to finalTotalSectors - 1
        var currentSector = 0
        var bytesWritten = 0
        let sectorMode = capacityConfig.sectorMode

        var reusableRaw2352 = [UInt8](repeating: 0, count: 2352)
        var lastEmitTime = Date.timeIntervalSinceReferenceDate - 1

        func emitSector(_ data2048: [UInt8], _ filenameLabel: String, _ operation: String) throws {
            if (currentSector & 0x1FF) == 0 {
                try Task.checkCancellation()
            }
            if isBinCue {
                wrapAsRaw2352SectorInto(data2048: data2048, lba: currentSector, mode: sectorMode, raw: &reusableRaw2352)
                try bufferedOut.write(reusableRaw2352, offset: 0, length: 2352)
                bytesWritten += 2352
            } else {
                try bufferedOut.write(data2048, offset: 0, length: SECTOR_SIZE)
                bytesWritten += SECTOR_SIZE
            }
            currentSector += 1
            if (currentSector & 0x7F) == 0 || currentSector == finalTotalSectors {
                let now = Date.timeIntervalSinceReferenceDate
                if currentSector == finalTotalSectors || now - lastEmitTime >= 0.12 {
                    lastEmitTime = now
                    emit(
                        ImageCreationProgress(
                            currentOperation: operation,
                            bytesWritten: bytesWritten,
                            totalBytes: max(totalOutputBytes, bytesWritten),
                            currentFilename: filenameLabel,
                            sectorsWritten: currentSector,
                            totalSectors: finalTotalSectors + estMixedAudioSectors
                        )
                    )
                }
            }
        }

        func padToLba(_ targetLba: Int, _ operation: String) throws {
            let zero = [UInt8](repeating: 0, count: SECTOR_SIZE)
            while currentSector < targetLba {
                try emitSector(zero, "", operation)
            }
        }

        func writeChunked(_ bytes: [UInt8], _ operation: String, _ label: String) throws {
            var offset = 0
            while offset < bytes.count {
                var sec = [UInt8](repeating: 0, count: SECTOR_SIZE)
                let len = min(SECTOR_SIZE, bytes.count - offset)
                sec.copyBytes(from: bytes, sourceOffset: offset, destOffset: 0, length: len)
                try emitSector(sec, label, operation)
                offset += SECTOR_SIZE
            }
        }

        do {
            emit(
                ImageCreationProgress(
                    currentOperation: "Initializing optical volume structures...",
                    bytesWritten: 0,
                    totalBytes: totalOutputBytes,
                    currentFilename: metadata.volumeLabel,
                    sectorsWritten: 0,
                    totalSectors: finalTotalSectors
                )
            )

            try padToLba(16, "Writing System Area (Sectors 0–15)...")

            if usesIso {
                let rootIso = allDirsBfs[0]
                try emitSector(
                    Iso9660DirectoryBuilder.buildVolumeDescriptor(
                        type: 1, metadata: metadata, totalSectors: finalTotalSectors,
                        pathTableBytes: pathTableBytes, lPathLba: lPathLba, mPathLba: mPathLba,
                        rootDirLba: rootIso.isoDirLba, rootDirBytes: rootIso.isoDirBytes, isJoliet: false,
                        copyProtectionEnabled: fsConfig.copyProtectionEnabled
                    ),
                    metadata.volumeLabel,
                    "Writing ISO 9660 Primary Volume Descriptor..."
                )
                if usesBoot {
                    try emitSector(
                        Iso9660DirectoryBuilder.buildElToritoBootRecord(bootCatalogLba: bootCatalogLba),
                        bootConfig.bootImageName,
                        "Writing El Torito Boot Record..."
                    )
                }
                if usesJoliet {
                    try emitSector(
                        Iso9660DirectoryBuilder.buildVolumeDescriptor(
                            type: 2, metadata: metadata, totalSectors: finalTotalSectors,
                            pathTableBytes: jPathTableBytes, lPathLba: jLPathLba, mPathLba: jMPathLba,
                            rootDirLba: rootIso.jolietDirLba, rootDirBytes: rootIso.jolietDirBytes, isJoliet: true,
                            copyProtectionEnabled: fsConfig.copyProtectionEnabled
                        ),
                        metadata.volumeLabel,
                        "Writing Joliet Supplementary Volume Descriptor..."
                    )
                }
                try emitSector(
                    Iso9660DirectoryBuilder.buildTerminatorDescriptor(),
                    "",
                    "Writing Volume Descriptor Terminator..."
                )
            }

            if usesUdf {
                for sec in UdfVolumeBuilder.buildVrsSectors(revision: fsConfig.udfRevision) {
                    try emitSector(sec, "", "Writing UDF Volume Recognition Sequence...")
                }
                try padToLba(32, "Aligning to UDF Main VDS...")

                let mainVds = UdfVolumeBuilder.buildVolumeDescriptorSequence(
                    baseLba: 32, revision: fsConfig.udfRevision, metadata: metadata,
                    partitionStartLba: partitionStartLba, partitionLengthSectors: partitionLengthSectors, lvidLba: 64
                )
                try writeChunked(mainVds, "Writing UDF Main Volume Descriptor Sequence...", "")

                let reserveVds = UdfVolumeBuilder.buildVolumeDescriptorSequence(
                    baseLba: 48, revision: fsConfig.udfRevision, metadata: metadata,
                    partitionStartLba: partitionStartLba, partitionLengthSectors: partitionLengthSectors, lvidLba: 64
                )
                try writeChunked(reserveVds, "Writing UDF Reserve Volume Descriptor Sequence...", "")

                let lvid = UdfVolumeBuilder.buildLvidSectors(
                    lvidLba: 64, revision: fsConfig.udfRevision, metadata: metadata,
                    fileCount: allFiles.count, dirCount: allDirsBfs.count,
                    nextUniqueId: nextUniqueId, partitionLengthSectors: partitionLengthSectors
                )
                try writeChunked(lvid, "Writing UDF Logical Volume Integrity...", "")
            }

            if usesUdf && usesIso && lPathLba >= 257 {
                try padToLba(256, "Padding to UDF Anchor LBA 256...")
                try emitSector(
                    UdfVolumeBuilder.buildAvdpSector(avdpLba: 256, revision: fsConfig.udfRevision, mainVdsLba: 32, reserveVdsLba: 48),
                    "",
                    "Writing UDF Anchor Volume Descriptor Pointer..."
                )
            }

            if usesIso {
                try padToLba(lPathLba, "Aligning ISO Path Tables...")
                let isoTables = Iso9660DirectoryBuilder.buildPathTables(allDirsBfs: allDirsBfs, isJoliet: false)
                try writeChunked(padToSector(isoTables.first), "Writing ISO L-Path Table...", "")
                try writeChunked(padToSector(isoTables.second), "Writing ISO M-Path Table...", "")

                if usesJoliet {
                    let jTables = Iso9660DirectoryBuilder.buildPathTables(allDirsBfs: allDirsBfs, isJoliet: true)
                    try writeChunked(padToSector(jTables.first), "Writing Joliet L-Path Table...", "")
                    try writeChunked(padToSector(jTables.second), "Writing Joliet M-Path Table...", "")
                }

                if usesBoot, let bootSrc = bootConfig.bootImageSource {
                    let sysType = bootConfig.emulationType == .hardDisk ? extractHardDiskPartitionType(bootSrc) : 0
                    try emitSector(
                        Iso9660DirectoryBuilder.buildElToritoBootCatalog(
                            bootConfig: bootConfig, bootImageLba: bootImageLba,
                            efiBootImageLba: efiBootImageLba, systemTypeByte: sysType
                        ),
                        bootConfig.bootImageName,
                        "Writing El Torito Boot Catalog..."
                    )
                    let shouldPatchBit = bootConfig.patchBootInfoTable &&
                        bootConfig.emulationType == .noEmulation &&
                        bootConfig.platform == .x86Bios &&
                        bootConfig.bootImageSize >= 64
                    var bitChecksum = 0
                    if shouldPatchBit {
                        bitChecksum = try computeBootInfoTableChecksum(source: bootSrc, totalSize: bootConfig.bootImageSize)
                    }

                    var bootSecIdx = 0
                    try streamSourceSectors(
                        source: bootSrc,
                        filename: bootConfig.bootImageName,
                        operation: "Writing Boot Image (\(bootConfig.bootImageName))...",
                        emitSector: { sec, fname, op in
                            var data = sec
                            if bootSecIdx == 0 && shouldPatchBit {
                                Iso9660DirectoryBuilder.patchBootInfoTableSector(
                                    sector0: &data, pvdLba: 16, bootImageLba: bootImageLba,
                                    bootImageLength: bootConfig.bootImageSize, checksumFromByte64: bitChecksum
                                )
                            }
                            bootSecIdx += 1
                            try emitSector(data, fname, op)
                        }
                    )
                    try padToLba(bootImageLba + bootImageSectors, "Aligning El Torito Boot Image...")

                    if let efiSrc = bootConfig.secondaryEfiSource {
                        try streamSourceSectors(
                            source: efiSrc,
                            filename: bootConfig.secondaryEfiName,
                            operation: "Writing UEFI Boot Image (\(bootConfig.secondaryEfiName))...",
                            emitSector: { sec, fname, op in try emitSector(sec, fname, op) }
                        )
                        try padToLba(efiBootImageLba + efiBootImageSectors, "Aligning UEFI Boot Image...")
                    }
                }

                for dir in allDirsBfs {
                    let dirBytes = Iso9660DirectoryBuilder.buildDirectoryBytes(
                        dir: dir, isJoliet: false, includeRockRidge: fsConfig.includeRockRidge,
                        allowsMultiExtent: allowsMultiExtent, isRoot: dir.parent == nil
                    )
                    try writeChunked(dirBytes, "Writing ISO Directory: /\(dir.isoName)", dir.folder.name)
                }

                if usesJoliet {
                    for dir in allDirsBfs {
                        let jDirBytes = Iso9660DirectoryBuilder.buildDirectoryBytes(
                            dir: dir, isJoliet: true, includeRockRidge: false,
                            allowsMultiExtent: allowsMultiExtent, isRoot: dir.parent == nil
                        )
                        try writeChunked(jDirBytes, "Writing Joliet Directory: /\(dir.jolietName)", dir.folder.name)
                    }
                }
            }

            if usesUdf {
                if currentSector <= 256 {
                    try padToLba(256, "Padding to UDF Anchor LBA 256...")
                    try emitSector(
                        UdfVolumeBuilder.buildAvdpSector(avdpLba: 256, revision: fsConfig.udfRevision, mainVdsLba: 32, reserveVdsLba: 48),
                        "",
                        "Writing UDF Anchor Volume Descriptor Pointer..."
                    )
                }
                try padToLba(partitionStartLba, "Aligning UDF Partition Start...")

                let fsd = UdfVolumeBuilder.buildFileSetDescriptor(
                    revision: fsConfig.udfRevision, metadata: metadata, rootDirFeRelLba: rootPlanned.udfFeRelLba
                )
                try writeChunked(fsd, "Writing UDF File Set Descriptor...", "")

                for dir in allDirsBfs {
                    let fidBytes = UdfVolumeBuilder.buildDirectoryFidsWithExactIcb(
                        dir: dir, fileIcbMap: fileUdfUniqueIdMap, revision: fsConfig.udfRevision
                    )
                    let fidSectors = (fidBytes.count + SECTOR_SIZE - 1) / SECTOR_SIZE
                    let feSector = UdfVolumeBuilder.buildFileEntrySector(
                        feRelLba: dir.udfFeRelLba,
                        revision: fsConfig.udfRevision,
                        isDirectory: true,
                        informationLength: fidBytes.count,
                        logicalBlocksRecorded: fidSectors,
                        linkCount: 1 + dir.subDirs.count,
                        timestampMillis: dir.folder.modifiedAtMillis,
                        uniqueId: dir.udfUniqueId,
                        dataStartRelLba: dir.udfFidRelLba,
                        useExtendedEntry: useExtendedUdfEntry
                    )
                    try emitSector(feSector, dir.folder.name, "Writing UDF Directory Entry: \(dir.folder.name)")
                    try writeChunked(padToSector(fidBytes), "Writing UDF Directory FIDs: \(dir.folder.name)", dir.folder.name)
                }

                for pf in allFiles {
                    guard let icb = fileUdfUniqueIdMap[pf.file.id] else {
                        throw DiscForgeError.invalidState("Missing UDF file entry for '\(pf.file.name)'.")
                    }
                    let dataStartRelLba = pf.sectorCount > 0 ? pf.dataStartLba - partitionStartLba : 0
                    let feSector = UdfVolumeBuilder.buildFileEntrySector(
                        feRelLba: icb.first,
                        revision: fsConfig.udfRevision,
                        isDirectory: false,
                        informationLength: pf.file.source.sizeBytes,
                        logicalBlocksRecorded: pf.sectorCount,
                        linkCount: 1,
                        timestampMillis: pf.file.modifiedAtMillis,
                        uniqueId: icb.second,
                        dataStartRelLba: dataStartRelLba,
                        useExtendedEntry: useExtendedUdfEntry
                    )
                    try emitSector(feSector, pf.file.name, "Writing UDF File Entry: \(pf.file.name)")
                }
            }

            for pf in allFiles {
                if pf.sectorCount > 0 {
                    try padToLba(pf.dataStartLba, "Aligning file extent...")
                    try streamSourceSectors(
                        source: pf.file.source,
                        filename: pf.file.name,
                        operation: "Writing data: \(pf.file.name)",
                        emitSector: { sec, fname, op in try emitSector(sec, fname, op) }
                    )
                }
            }

            if trailingAvdpNeeded {
                let trailingAvdpLba = finalTotalSectors - 1
                try padToLba(trailingAvdpLba, "Padding disc image capacity...")
                try emitSector(
                    UdfVolumeBuilder.buildAvdpSector(avdpLba: trailingAvdpLba, revision: fsConfig.udfRevision, mainVdsLba: 32, reserveVdsLba: 48),
                    "",
                    "Writing Closing UDF Anchor Descriptor..."
                )
            } else {
                try padToLba(finalTotalSectors, "Padding Track 01 data boundary...")
            }

            // Append Mixed-Mode audio tracks 02..N
            var mixedAudioSectors = [Int]()
            let mixedDataPregapSectors = hasMixedAudio ? 150 : 0
            if hasMixedAudio {
                let silentAudioSector = [UInt8](repeating: 0, count: 2352)
                for _ in 0..<mixedDataPregapSectors {
                    try bufferedOut.write(silentAudioSector, offset: 0, length: 2352)
                }
                currentSector += mixedDataPregapSectors
                bytesWritten += mixedDataPregapSectors * 2352

                for (idx, track) in mixedAudioTracks.enumerated() {
                    try Task.checkCancellation()
                    let trackNum = idx + 2
                    emit(
                        ImageCreationProgress(
                            currentOperation: String(format: "Encoding Mixed Audio Track %02ld (", trackNum) + track.name + ")...",
                            bytesWritten: bytesWritten,
                            totalBytes: max(totalOutputBytes, bytesWritten + 2352),
                            currentFilename: track.name,
                            sectorsWritten: currentSector,
                            totalSectors: max(finalTotalSectors + estMixedAudioSectors, currentSector + 1)
                        )
                    )
                    let secCount = try await AudioCdEngine.writeTrackAsCdDaSectors(
                        streamResolver: streamResolver,
                        source: track.source,
                        filename: track.name,
                        output: bufferedOut,
                        onBytesWritten: nil
                    )
                    mixedAudioSectors.append(secCount)
                    currentSector += secCount
                    bytesWritten += secCount * 2352
                }
            }

            if isBinCue, let cueOut = cueOutputStream {
                let trackMode: String
                switch sectorMode {
                case .mode2Form1_2048, .mode2Form2_2324: trackMode = "MODE2/2352"
                case .audio2352: trackMode = "AUDIO"
                case .mode1_2048: trackMode = "MODE1/2352"
                }
                let cueContent: String
                if let custom = customCueSheetText, !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    cueContent = AudioCdEngine.patchCueBinFilename(cueText: custom, actualBinFilename: binFilenameForCue)
                } else if hasMixedAudio {
                    cueContent = AudioCdEngine.buildMixedAudioDataCueSheet(
                        binFilename: binFilenameForCue,
                        volumeLabel: metadata.volumeLabel,
                        dataTrackMode: trackMode,
                        dataTrackSectors: finalTotalSectors,
                        dataPregapGapSectors: mixedDataPregapSectors,
                        audioTrackTitles: mixedAudioTracks.map { $0.name },
                        audioTrackSectorCounts: mixedAudioSectors,
                        discMeta: audioCdMetadata,
                        audioTrackMetaList: mixedAudioTracks.map { trackMetadataMap[$0.id] ?? AudioTrackMetadata() },
                        copyProtectionEnabled: fsConfig.copyProtectionEnabled
                    )
                } else {
                    var text = ""
                    if fsConfig.copyProtectionEnabled {
                        text += "REM COPY_PROTECTION ON\n"
                        text += "REM NOTICE \"Optical copy-protection marker flagged (plain data sectors only)\"\n"
                    }
                    text += "FILE \"\(binFilenameForCue)\" BINARY\n"
                    text += "  TRACK 01 \(trackMode)\n"
                    text += "    INDEX 01 00:00:00\n"
                    cueContent = text
                }
                try cueOut.write(Array(cueContent.utf8))
                try cueOut.flush()
            }

            try bufferedOut.flush()
            try outputStream.flush()
            emit(
                ImageCreationProgress(
                    currentOperation: "Image generation completed successfully",
                    bytesWritten: bytesWritten,
                    totalBytes: max(bytesWritten, 1),
                    currentFilename: metadata.volumeLabel,
                    sectorsWritten: currentSector,
                    totalSectors: max(currentSector, 1),
                    isCompleted: true
                )
            )
        } catch is CancellationError {
            emit(
                ImageCreationProgress(
                    currentOperation: "Image generation cancelled",
                    bytesWritten: bytesWritten,
                    totalBytes: max(totalOutputBytes, bytesWritten),
                    currentFilename: "",
                    sectorsWritten: currentSector,
                    totalSectors: finalTotalSectors + estMixedAudioSectors,
                    isCancelled: true
                )
            )
            throw CancellationError()
        }
    }

    // MARK: - Audio CD (BIN/CUE) branch

    private func writeAudioCd(
        root: DiscFolder,
        fsConfig: FileSystemConfig,
        metadata: DiscMetadata,
        bufferedOut: OutputByteStream,
        cueOutputStream: OutputByteStream?,
        binFilenameForCue: String,
        customCueSheetText: String?,
        audioCdMetadata: AudioCdDiscMetadata,
        trackMetadataMap: [String: AudioTrackMetadata],
        authoringMode: DiscAuthoringMode,
        emit: (ImageCreationProgress) -> Void
    ) async throws {
        let tracks = AudioCdEngine.collectOrderedAudioTracks(root: root)
        if tracks.isEmpty {
            throw DiscForgeError.invalidState("Audio CD requires at least one audio track (.wav, .mp3, .aiff, .m4a, .wma, .flac, .ogg).")
        }
        var extraDataRoot: DiscFolder? = nil
        if authoringMode == .audioCdEnhanced && audioCdMetadata.isEnhancedCdExtra {
            extraDataRoot = AudioCdEngine.collectEnhancedExtraDataRoot(root: root)
        }
        let cdSector = AudioCdEngine.CD_SECTOR_SIZE
        let estimatedSectorsPerTrack = tracks.map { AudioCdEngine.estimateAudioCdTrackSectors(file: $0) }
        let estAudioSectors = estimatedSectorsPerTrack.reduce(0, +).coerceAtLeast(150)
        let estTotalSectors = (estAudioSectors + (extraDataRoot != nil ? 450 : 0)).coerceAtLeast(150)
        let estTotalBytes = estTotalSectors * cdSector

        var totalSectorsWritten = 0
        var totalBytesWritten = 0
        var actualTrackSectors = [Int]()

        emit(
            ImageCreationProgress(
                currentOperation: "Converting \(tracks.count) audio track(s) to 16-bit 44.1 kHz PCM...",
                bytesWritten: 0,
                totalBytes: estTotalBytes,
                currentFilename: tracks[0].name,
                sectorsWritten: 0,
                totalSectors: estTotalSectors
            )
        )

        do {
            for (idx, track) in tracks.enumerated() {
                try Task.checkCancellation()
                let trackNum = idx + 1
                let opLabel = String(format: "Converting Track %02ld/%02ld (", trackNum, tracks.count) + track.name + ") to 16-bit WAV PCM..."
                emit(
                    ImageCreationProgress(
                        currentOperation: opLabel,
                        bytesWritten: totalBytesWritten,
                        totalBytes: max(estTotalBytes, totalBytesWritten + cdSector),
                        currentFilename: track.name,
                        sectorsWritten: totalSectorsWritten,
                        totalSectors: max(estTotalSectors, totalSectorsWritten + 1)
                    )
                )
                let sectorsForTrack = try await AudioCdEngine.writeTrackAsCdDaSectors(
                    streamResolver: streamResolver,
                    source: track.source,
                    filename: track.name,
                    output: bufferedOut,
                    onBytesWritten: nil
                )
                actualTrackSectors.append(sectorsForTrack)
                totalSectorsWritten += sectorsForTrack
                totalBytesWritten = totalSectorsWritten * cdSector
                emit(
                    ImageCreationProgress(
                        currentOperation: String(format: "Encoded Track %02ld (%ld sectors • 16-bit PCM)", trackNum, sectorsForTrack),
                        bytesWritten: totalBytesWritten,
                        totalBytes: max(estTotalBytes, totalBytesWritten),
                        currentFilename: track.name,
                        sectorsWritten: totalSectorsWritten,
                        totalSectors: max(estTotalSectors, totalSectorsWritten)
                    )
                )
            }

            var extraDataSectorsWritten = 0
            let extraDataStartSector = totalSectorsWritten
            if let extraRoot = extraDataRoot {
                let zeroFrame = [UInt8](repeating: 0, count: 2352)
                for _ in 0..<150 {
                    try bufferedOut.write(zeroFrame, offset: 0, length: 2352)
                }
                totalSectorsWritten += 150
                var extraFs = fsConfig
                extraFs.preset = .iso9660Joliet
                extraFs.includeJoliet = true
                extraFs.includeUdf = false
                extraDataSectorsWritten = try await writeRawIsoSessionToStream(
                    root: extraRoot,
                    fsConfig: extraFs,
                    sectorMode: .mode1_2048,
                    metadata: metadata,
                    bootConfig: BootConfig(),
                    bufferedOut: bufferedOut,
                    startingSectorOffset: totalSectorsWritten
                )
                totalSectorsWritten += extraDataSectorsWritten
                totalBytesWritten = totalSectorsWritten * cdSector
            }

            try bufferedOut.flush()

            if let cueOut = cueOutputStream {
                var finalCue: String
                let customBlank = (customCueSheetText ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if let custom = customCueSheetText, !customBlank {
                    finalCue = AudioCdEngine.patchCueBinFilename(cueText: custom, actualBinFilename: binFilenameForCue)
                } else {
                    func ifBlank(_ s: String, _ d: String) -> String {
                        return s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? d : s
                    }
                    finalCue = AudioCdEngine.buildAudioCdCueSheet(
                        binFilename: binFilenameForCue,
                        title: ifBlank(audioCdMetadata.albumTitle, ifBlank(metadata.volumeLabel, "Audio CD")),
                        performer: ifBlank(audioCdMetadata.albumPerformer, ifBlank(metadata.publisherId, "Various Artists")),
                        trackTitles: tracks.map { $0.name },
                        trackSectorCounts: actualTrackSectors,
                        discMeta: audioCdMetadata,
                        trackMetaList: tracks.map { trackMetadataMap[$0.id] ?? AudioTrackMetadata() }
                    )
                }
                if extraDataRoot != nil && extraDataSectorsWritten > 0 && customBlank {
                    let extraTrackNum = tracks.count + 1
                    var sb = finalCue.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
                    sb += "  REM SESSION 02 (CD-Extra Data)\n"
                    sb += String(format: "  TRACK %02ld MODE1/2352\n", extraTrackNum)
                    sb += "    TITLE \"CD-Extra Data\"\n"
                    sb += "    INDEX 00 \(AudioCdEngine.formatCdMsf(sectorOffset: extraDataStartSector))\n"
                    sb += "    INDEX 01 \(AudioCdEngine.formatCdMsf(sectorOffset: extraDataStartSector + 150))\n"
                    finalCue = sb
                }
                try cueOut.write(Array(finalCue.utf8))
                try cueOut.flush()
            }

            emit(
                ImageCreationProgress(
                    currentOperation: "Audio CD BIN/CUE completed (\(tracks.count) track(s), \(totalSectorsWritten) sectors)",
                    bytesWritten: totalBytesWritten,
                    totalBytes: totalBytesWritten,
                    currentFilename: binFilenameForCue,
                    sectorsWritten: totalSectorsWritten,
                    totalSectors: totalSectorsWritten,
                    isCompleted: true
                )
            )
        } catch is CancellationError {
            emit(
                ImageCreationProgress(
                    currentOperation: "Audio CD conversion cancelled",
                    bytesWritten: totalBytesWritten,
                    totalBytes: max(estTotalBytes, totalBytesWritten),
                    currentFilename: "",
                    sectorsWritten: totalSectorsWritten,
                    totalSectors: estTotalSectors,
                    isCancelled: true
                )
            )
            throw CancellationError()
        }
    }

    // MARK: - Helpers

    private func streamSourceSectors(
        source: FileContentSource,
        filename: String,
        operation: String,
        emitSector: ([UInt8], String, String) throws -> Void
    ) throws {
        let expectedBytes = source.sizeBytes
        var remaining = expectedBytes
        let input = try streamResolver.openStream(source: source)
        defer { input.close() }
        while remaining > 0 {
            try Task.checkCancellation()
            let toRead = min(SECTOR_SIZE, remaining)
            var buf = [UInt8]()
            buf.reserveCapacity(SECTOR_SIZE)
            while buf.count < toRead {
                let chunk = try input.read(maxLength: toRead - buf.count)
                if chunk.isEmpty { break }
                buf.append(contentsOf: chunk)
            }
            if buf.count < toRead {
                throw DiscForgeError.io("Unexpected EOF while reading \(filename) (expected \(expectedBytes) bytes)")
            }
            if buf.count < SECTOR_SIZE {
                buf.append(contentsOf: [UInt8](repeating: 0, count: SECTOR_SIZE - buf.count))
            }
            try emitSector(buf, filename, operation)
            remaining -= toRead
        }
    }

    private func extractHardDiskPartitionType(_ source: FileContentSource) -> Int {
        guard let input = try? streamResolver.openStream(source: source) else { return 0 }
        defer { input.close() }
        var mbr = [UInt8]()
        while mbr.count < 512 {
            guard let chunk = try? input.read(maxLength: 512 - mbr.count), !chunk.isEmpty else { break }
            mbr.append(contentsOf: chunk)
        }
        if mbr.count >= 512 && Int(mbr[510]) == 0x55 && Int(mbr[511]) == 0xAA {
            return Int(mbr[450])
        }
        return 0
    }

    private func computeBootInfoTableChecksum(source: FileContentSource, totalSize: Int) throws -> Int {
        if totalSize <= 64 { return 0 }
        var sum = 0
        let input = try streamResolver.openStream(source: source)
        defer { input.close() }

        var skipped = 0
        while skipped < 64 {
            let chunk = try input.read(maxLength: 64 - skipped)
            if chunk.isEmpty { return 0 }
            skipped += chunk.count
        }

        var word = [Int](repeating: 0, count: 4)
        var wordIdx = 0
        var remaining = totalSize - 64
        while remaining > 0 {
            let chunk = try input.read(maxLength: min(64 * 1024, remaining))
            if chunk.isEmpty { break }
            for b in chunk {
                word[wordIdx] = Int(b)
                wordIdx += 1
                if wordIdx == 4 {
                    let v = word[0] | (word[1] << 8) | (word[2] << 16) | (word[3] << 24)
                    sum = (sum + v) & 0xFFFF_FFFF
                    wordIdx = 0
                }
            }
            remaining -= chunk.count
        }
        if wordIdx > 0 {
            for k in wordIdx..<4 { word[k] = 0 }
            let v = word[0] | (word[1] << 8) | (word[2] << 16) | (word[3] << 24)
            sum = (sum + v) & 0xFFFF_FFFF
        }
        return sum & 0xFFFF_FFFF
    }

    private func padToSector(_ bytes: [UInt8]) -> [UInt8] {
        if bytes.isEmpty { return [UInt8](repeating: 0, count: SECTOR_SIZE) }
        let rem = bytes.count % SECTOR_SIZE
        return rem == 0 ? bytes : bytes.copyOf(bytes.count + (SECTOR_SIZE - rem))
    }

    private func wrapAsRaw2352SectorInto(data2048: [UInt8], lba: Int, mode: SectorMode, raw: inout [UInt8]) {
        for i in 0..<2352 { raw[i] = 0 }
        raw[0] = 0x00
        for i in 1...10 { raw[i] = 0xFF }
        raw[11] = 0x00
        let totalFrames = lba + 150
        raw[12] = BinaryPrimitives.intToBcd(value: totalFrames / (75 * 60))
        raw[13] = BinaryPrimitives.intToBcd(value: (totalFrames / 75) % 60)
        raw[14] = BinaryPrimitives.intToBcd(value: totalFrames % 75)

        switch mode {
        case .mode1_2048:
            raw[15] = 0x01
            raw.copyBytes(from: data2048, sourceOffset: 0, destOffset: 16, length: SECTOR_SIZE)
            BinaryPrimitives.putU32LE(buf: &raw, offset: 2064, value: BinaryPrimitives.computeEdc(buf: raw, offset: 0, length: 2064))
        case .mode2Form1_2048, .mode2Form2_2324:
            raw[15] = 0x02
            raw[16] = 0x00; raw[17] = 0x00; raw[18] = 0x08; raw[19] = 0x00
            raw[20] = 0x00; raw[21] = 0x00; raw[22] = 0x08; raw[23] = 0x00
            raw.copyBytes(from: data2048, sourceOffset: 0, destOffset: 24, length: SECTOR_SIZE)
            BinaryPrimitives.putU32LE(buf: &raw, offset: 2072, value: BinaryPrimitives.computeEdc(buf: raw, offset: 16, length: 2056))
        case .audio2352:
            raw.copyBytes(from: data2048, sourceOffset: 0, destOffset: 0, length: SECTOR_SIZE)
        }
    }

    /// Builds a standalone ISO 9660/Joliet image in memory and appends it to `bufferedOut` as raw 2352-byte sectors.
    private func writeRawIsoSessionToStream(
        root: DiscFolder,
        fsConfig: FileSystemConfig,
        sectorMode: SectorMode,
        metadata: DiscMetadata,
        bootConfig: BootConfig,
        bufferedOut: OutputByteStream,
        startingSectorOffset: Int
    ) async throws -> Int {
        let temp = MemoryOutputStream()
        var isoFs = fsConfig
        isoFs.outputFormat = .iso
        let stream = writeImage(
            root: root,
            fsConfig: isoFs,
            capacityConfig: DiscCapacityConfig(
                mediaPreset: .cdR700,
                totalSectors: 300,
                sectorMode: .mode1_2048,
                fullCapacityPadding: false
            ),
            metadata: metadata,
            bootConfig: bootConfig,
            outputStream: temp
        )
        for try await _ in stream { }
        try Task.checkCancellation()

        let isoBytes = temp.bytes
        let isoSectors = (isoBytes.count / SECTOR_SIZE).coerceAtLeast(1)
        let paddedSectors = max(isoSectors, 300)
        var secBuf = [UInt8](repeating: 0, count: SECTOR_SIZE)
        var rawBuf = [UInt8](repeating: 0, count: 2352)
        for i in 0..<paddedSectors {
            if (i & 0x7F) == 0 {
                try Task.checkCancellation()
            }
            for k in 0..<SECTOR_SIZE { secBuf[k] = 0 }
            let off = i * SECTOR_SIZE
            if off + SECTOR_SIZE <= isoBytes.count {
                secBuf.copyBytes(from: isoBytes, sourceOffset: off, destOffset: 0, length: SECTOR_SIZE)
            }
            wrapAsRaw2352SectorInto(data2048: secBuf, lba: startingSectorOffset + i, mode: sectorMode, raw: &rawBuf)
            try bufferedOut.write(rawBuf, offset: 0, length: 2352)
        }
        return paddedSectors
    }

    private func deduplicateName(base: String, used: inout Set<String>, isDir: Bool, maxLen: Int) -> String {
        let key = base.uppercased()
        if used.insert(key).inserted { return base }
        var idx = 2
        while true {
            let suffix = "_\(idx)"
            let candidate: String
            if !isDir && base.contains(".") {
                let stemPart = base.substringBeforeLast(".")
                let ext = "." + base.substringAfterLast(".")
                let stem = stemPart.take((maxLen - ext.utf16.count - suffix.utf16.count).coerceAtLeast(1))
                candidate = stem + suffix + ext
            } else {
                candidate = base.take((maxLen - suffix.utf16.count).coerceAtLeast(1)) + suffix
            }
            if used.insert(candidate.uppercased()).inserted { return candidate }
            idx += 1
        }
    }
}
