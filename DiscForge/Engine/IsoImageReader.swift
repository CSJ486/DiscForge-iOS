import Foundation
import CryptoKit

private struct UdfVisitKey: Hashable {
    let partRef: Int
    let feRelLba: Int
}

private func isoRdIsBlank(_ s: String) -> Bool {
    return s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
}

private func isoRdIfBlank(_ s: String, _ fallback: String) -> String {
    return isoRdIsBlank(s) ? fallback : s
}

final class IsoImageReader {

    private let SECTOR_SIZE = BinaryPrimitives.SECTOR_SIZE

    init() {}

    func openLocalFile(file: URL) throws -> RandomAccessSectorSource {
        return try FileSectorSource(url: file)
    }

    /// Replacement for the SAF `openSafUri`: opens a (security-scoped) file URL picked by the user.
    func openPickedFile(url: URL) throws -> RandomAccessSectorSource {
        return try FileSectorSource(url: url)
    }

    func inspectImage(
        source: RandomAccessSectorSource,
        filename: String,
        uriString: String
    ) async throws -> ImageInspectionResult {
        let totalBytes = source.totalRawBytes
        let physicalSectorSize = source.isRaw2352 ? 2352 : SECTOR_SIZE
        let totalSectors = totalBytes / physicalSectorSize
        var checks = [String]()
        var warnings = [String]()

        var hasIso = false
        var hasJoliet = false
        var hasRockRidge = false
        var isBootable = false
        var bootDetails: String? = nil
        var bootCatalogLba = 0

        var isoVolumeLabel = ""
        var jolietVolumeLabel = ""
        var systemId = ""
        var publisherId = ""
        var applicationId = ""
        var creationTimestamp = ""
        var pvdSpaceSectors = 0
        var isoRootLba = 0
        var isoRootSize = 0
        var jolietRootLba = 0
        var jolietRootSize = 0

        var lba = 16
        var udfVrsFound = false
        var udfNsr = ""
        while lba < min(totalSectors, 48) {
            try Task.checkCancellation()
            let sec = try source.readSector(lba: lba)
            let sig = BinaryPrimitives.decodeAscii(sec, offset: 1, length: 5)
            if sig == "CD001" {
                let type = Int(sec[0])
                switch type {
                case 1:
                    hasIso = true
                    systemId = BinaryPrimitives.decodeAscii(sec, offset: 8, length: 32).trimmingCharacters(in: .whitespacesAndNewlines)
                    isoVolumeLabel = BinaryPrimitives.decodeAscii(sec, offset: 40, length: 32).trimmingCharacters(in: .whitespacesAndNewlines)
                    pvdSpaceSectors = BinaryPrimitives.getU32LE(buf: sec, offset: 80)
                    isoRootLba = BinaryPrimitives.getU32LE(buf: sec, offset: 158)
                    isoRootSize = BinaryPrimitives.getU32LE(buf: sec, offset: 166)
                    publisherId = BinaryPrimitives.decodeAscii(sec, offset: 318, length: 128).trimmingCharacters(in: .whitespacesAndNewlines)
                    applicationId = BinaryPrimitives.decodeAscii(sec, offset: 574, length: 128).trimmingCharacters(in: .whitespacesAndNewlines)
                    creationTimestamp = parseIso17Date(sec, 813)
                    checks.append("ISO 9660 Primary Volume Descriptor valid at LBA \(lba)")
                case 0:
                    let bootSysId = BinaryPrimitives.decodeAscii(sec, offset: 7, length: 32)
                        .trimmingCharacters(inString: "\u{0000} ")
                    if bootSysId.hasPrefix("EL TORITO") {
                        isBootable = true
                        bootCatalogLba = BinaryPrimitives.getU32LE(buf: sec, offset: 71)
                        checks.append("El Torito Boot Record detected at LBA \(lba) (Catalog LBA \(bootCatalogLba))")
                    }
                case 2:
                    let esc1 = Int(sec[88])
                    let esc2 = Int(sec[89])
                    let esc3 = Int(sec[90])
                    if esc1 == 0x25 && esc2 == 0x2F && (esc3 == 0x40 || esc3 == 0x43 || esc3 == 0x45) {
                        hasJoliet = true
                        jolietVolumeLabel = decodeJolietString(sec, 40, 32)
                        jolietRootLba = BinaryPrimitives.getU32LE(buf: sec, offset: 158)
                        jolietRootSize = BinaryPrimitives.getU32LE(buf: sec, offset: 166)
                        checks.append("Joliet Supplementary Volume Descriptor valid at LBA \(lba)")
                    }
                default:
                    break
                }
            } else if sig == "BEA01" {
                udfVrsFound = true
            } else if sig == "NSR02" || sig == "NSR03" {
                udfNsr = sig
            } else if sig == "TEA01" {
                break
            } else if hasIso && !udfVrsFound {
                break
            }
            lba += 1
        }

        // El Torito boot catalog
        var rawBootEntries = [InspectedBootEntry]()
        if isBootable && bootCatalogLba >= 1 && bootCatalogLba < totalSectors {
            let cat = try source.readSector(lba: bootCatalogLba)
            var sum = 0
            var i = 0
            while i < 32 {
                sum = (sum + BinaryPrimitives.getU16LE(buf: cat, offset: i)) & 0xFFFF
                i += 2
            }
            let sigOk = Int(cat[30]) == 0x55 && Int(cat[31]) == 0xAA
            if sum == 0 && sigOk {
                checks.append("El Torito Boot Catalog checksum & 0x55AA signature verified")
                let initialPlatform: BootPlatform = Int(cat[1]) == 0xEF ? .efi : .x86Bios
                if let e = parseCatalogEntry(cat: cat, offset: 32, platform: initialPlatform, source: source, totalSectors: totalSectors) {
                    rawBootEntries.append(e)
                }

                var pos = 64
                while pos + 32 <= SECTOR_SIZE {
                    let headerId = Int(cat[pos])
                    if headerId != 0x90 && headerId != 0x91 { break }
                    let secPlatform: BootPlatform = Int(cat[pos + 1]) == 0xEF ? .efi : .x86Bios
                    let entryCount = BinaryPrimitives.getU16LE(buf: cat, offset: pos + 2).coerceIn(0, 60)
                    pos += 32
                    for _ in 0..<entryCount {
                        if pos + 32 > SECTOR_SIZE { break }
                        if let e = parseCatalogEntry(cat: cat, offset: pos, platform: secPlatform, source: source, totalSectors: totalSectors) {
                            rawBootEntries.append(e)
                        }
                        pos += 32
                    }
                    if headerId == 0x91 { break }
                }

                if !rawBootEntries.isEmpty {
                    let descriptions = rawBootEntries.map { b -> String in
                        let pLabel = b.platform == .efi ? "UEFI" : "BIOS"
                        let bitTag = b.hasBootInfoTable ? ", BIT" : ""
                        return "\(pLabel) (\(b.emulationType.label)\(bitTag), LBA \(b.bootImageLba), \(b.sectorCount) sec)"
                    }.joined(separator: " + ")
                    bootDetails = "El Torito: \(descriptions)"
                } else {
                    let bootFlag = Int(cat[32])
                    let loadRba = BinaryPrimitives.getU32LE(buf: cat, offset: 40)
                    bootDetails = String(format: "El Torito, Boot Flag=0x%02lX, Boot Image LBA=%ld", bootFlag, loadRba)
                }
            } else {
                warnings.append("El Torito Boot Catalog checksum verification failed")
            }
        }

        // UDF
        var hasUdf = false
        var udfRevisionStr: String? = nil
        var udfPartitionStart = 0
        var udfFsdRelLba = 0
        var udfFsdPartRef = 0
        var udfVolumeLabel = ""
        var physicalPartitions = [Int: Int]()
        var logicalPartitionStarts = [Int: Int]()
        var metadataPartRefPending: (logicalRef: Int, physNum: Int, metaFeRel: Int)? = nil

        var avdpCandidates = [Int]()
        if 256 < totalSectors { avdpCandidates.append(256) }
        if totalSectors - 1 > 256 { avdpCandidates.append(totalSectors - 1) }
        if totalSectors - 256 > 256 { avdpCandidates.append(totalSectors - 256) }
        var seenCandidates = Set<Int>()
        avdpCandidates = avdpCandidates.filter { seenCandidates.insert($0).inserted }

        for avdpLba in avdpCandidates {
            let avdp = try source.readSector(lba: avdpLba)
            let tagId = BinaryPrimitives.getU16LE(buf: avdp, offset: 0)
            if tagId == 2 && verifyUdfTag(avdp, 0, avdpLba) {
                hasUdf = true
                checks.append("UDF Anchor Volume Descriptor Pointer (AVDP) verified at LBA \(avdpLba)")

                let candidatesVds: [(len: Int, lba: Int)] = [
                    (BinaryPrimitives.getU32LE(buf: avdp, offset: 16), BinaryPrimitives.getU32LE(buf: avdp, offset: 20)),
                    (BinaryPrimitives.getU32LE(buf: avdp, offset: 24), BinaryPrimitives.getU32LE(buf: avdp, offset: 28))
                ]
                let vdsExtents = candidatesVds.filter { $0.len > 0 && $0.lba >= 1 && $0.lba < totalSectors }

                for ext in vdsExtents {
                    let vdsSectors = ((ext.len + SECTOR_SIZE - 1) / SECTOR_SIZE).coerceIn(1, 32)
                    for i in 0..<vdsSectors {
                        let absLba = ext.lba + i
                        if absLba >= totalSectors { break }
                        let vSec = try source.readSector(lba: absLba)
                        let vTag = BinaryPrimitives.getU16LE(buf: vSec, offset: 0)
                        if vTag == 8 || vTag == 0 { break }
                        if !verifyUdfTag(vSec, 0, absLba) {
                            warnings.append("UDF VDS descriptor tag CRC mismatch at LBA \(absLba)")
                        }
                        switch vTag {
                        case 1:
                            if isoRdIsBlank(udfVolumeLabel) {
                                let dLen = Int(vSec[24 + 31])
                                if dLen > 1 {
                                    udfVolumeLabel = BinaryPrimitives.decodeUdfCs0(bytes: vSec, offset: 24, length: dLen - 1)
                                }
                            }
                        case 5:
                            let pNum = BinaryPrimitives.getU16LE(buf: vSec, offset: 22)
                            let pStart = BinaryPrimitives.getU32LE(buf: vSec, offset: 188)
                            physicalPartitions[pNum] = pStart
                            if pNum == 0 || udfPartitionStart == 0 {
                                udfPartitionStart = pStart
                            }
                        case 6:
                            let revLo = Int(vSec[240])
                            let revHi = Int(vSec[241])
                            let rev = (revHi << 8) | revLo
                            udfRevisionStr = String(format: "UDF %lx.%02lx", rev >> 8, rev & 0xFF)
                            udfFsdRelLba = BinaryPrimitives.getU32LE(buf: vSec, offset: 252)
                            udfFsdPartRef = BinaryPrimitives.getU16LE(buf: vSec, offset: 256)

                            let mapLen = BinaryPrimitives.getU32LE(buf: vSec, offset: 264).coerceIn(0, SECTOR_SIZE - 440)
                            let mapCount = BinaryPrimitives.getU32LE(buf: vSec, offset: 268).coerceIn(0, 16)
                            var mpPos = 440
                            var mpIdx = 0
                            while mpIdx < mapCount && mpPos + 6 <= 440 + mapLen {
                                let mapType = Int(vSec[mpPos])
                                let entryLen = Int(vSec[mpPos + 1])
                                if entryLen < 6 || mpPos + entryLen > 440 + mapLen { break }
                                if mapType == 1 {
                                    let physNum = BinaryPrimitives.getU16LE(buf: vSec, offset: mpPos + 4)
                                    logicalPartitionStarts[mpIdx] = physicalPartitions[physNum] ?? udfPartitionStart
                                } else if mapType == 2 && entryLen >= 64 {
                                    let mapId = BinaryPrimitives.decodeAscii(vSec, offset: mpPos + 5, length: 23)
                                    let physNum = BinaryPrimitives.getU16LE(buf: vSec, offset: mpPos + 38)
                                    if mapId.hasPrefix("*UDF Metadata") {
                                        let metaFeRel = BinaryPrimitives.getU32LE(buf: vSec, offset: mpPos + 40)
                                        metadataPartRefPending = (mpIdx, physNum, metaFeRel)
                                    } else {
                                        logicalPartitionStarts[mpIdx] = physicalPartitions[physNum] ?? udfPartitionStart
                                    }
                                }
                                mpPos += entryLen
                                mpIdx += 1
                            }
                        default:
                            break
                        }
                    }
                    if !physicalPartitions.isEmpty && udfRevisionStr != nil { break }
                }

                for (idx, baseLba) in physicalPartitions {
                    if logicalPartitionStarts[idx] == nil { logicalPartitionStarts[idx] = baseLba }
                }
                if let pending = metadataPartRefPending {
                    let basePhys = physicalPartitions[pending.physNum] ?? udfPartitionStart
                    let resolvedMetaStart = resolveUdfMetadataPartitionStart(source: source, physicalPartStart: basePhys, metaFeRelLba: pending.metaFeRel)
                    if resolvedMetaStart > 0 {
                        logicalPartitionStarts[pending.logicalRef] = resolvedMetaStart
                    }
                }

                if udfVrsFound {
                    checks.append("UDF Volume Recognition Sequence (\(udfNsr)) verified")
                }
                break
            }
        }

        // Directory hierarchy
        var entries = [InspectedDiscEntry]()
        var fileCount = 0
        var dirCount = 0
        var isoLevelDetected: String? = nil

        if hasIso {
            if isoRootLba > 0 && isoRootLba < totalSectors {
                let rootSec = try source.readSector(lba: isoRootLba)
                let recLen = Int(rootSec[0])
                let idLen = Int(rootSec[32])
                var p = 33 + idLen + (idLen % 2 == 0 ? 1 : 0)
                while p + 4 <= recLen && p + 4 <= SECTOR_SIZE {
                    let sig1 = Int(rootSec[p])
                    let sig2 = Int(rootSec[p + 1])
                    let eLen = Int(rootSec[p + 2])
                    if eLen < 4 || p + eLen > recLen { break }
                    if sig1 == 0x53 && sig2 == 0x50 { // 'S' 'P'
                        hasRockRidge = true
                        checks.append("Rock Ridge SUSP System Use Sharing Protocol detected")
                        break
                    }
                    p += eLen
                }
            }

            if hasJoliet && jolietRootLba > 0 {
                var visited = Set<Int>()
                try traverseIsoTree(source: source, dirLba: jolietRootLba, dirSize: jolietRootSize, parentPath: "",
                                    isJoliet: true, hasRockRidge: false, visitedDirLbas: &visited, out: &entries)
                isoLevelDetected = "ISO 9660 + Joliet"
            } else if hasUdf && udfPartitionStart > 0 {
                try traverseUdfTree(source: source, defaultPartStart: udfPartitionStart,
                                    logicalPartitionStarts: logicalPartitionStarts, fsdRelLba: udfFsdRelLba,
                                    fsdPartRef: udfFsdPartRef, totalSectors: totalSectors, out: &entries)
                isoLevelDetected = "ISO 9660"
                if entries.isEmpty && isoRootLba > 0 {
                    var visited = Set<Int>()
                    try traverseIsoTree(source: source, dirLba: isoRootLba, dirSize: isoRootSize, parentPath: "",
                                        isJoliet: false, hasRockRidge: hasRockRidge, visitedDirLbas: &visited, out: &entries)
                    isoLevelDetected = detectIsoLevel(entries)
                }
            } else if isoRootLba > 0 {
                var visited = Set<Int>()
                try traverseIsoTree(source: source, dirLba: isoRootLba, dirSize: isoRootSize, parentPath: "",
                                    isJoliet: false, hasRockRidge: hasRockRidge, visitedDirLbas: &visited, out: &entries)
                isoLevelDetected = detectIsoLevel(entries)
            }
        } else if hasUdf && udfPartitionStart > 0 {
            try traverseUdfTree(source: source, defaultPartStart: udfPartitionStart,
                                logicalPartitionStarts: logicalPartitionStarts, fsdRelLba: udfFsdRelLba,
                                fsdPartRef: udfFsdPartRef, totalSectors: totalSectors, out: &entries)
        }

        let refinedBootEntries: [InspectedBootEntry] = rawBootEntries.map { boot in
            if let match = entries.first(where: { !$0.isDirectory && $0.extentLba == boot.bootImageLba && $0.sizeBytes > 0 }) {
                var copy = boot
                copy.estimatedSizeBytes = match.sizeBytes
                return copy
            }
            return boot
        }

        for e in entries {
            if e.isDirectory { dirCount += 1 } else { fileCount += 1 }
            if !e.isDirectory && e.sizeBytes > 0 {
                let endSector = e.extentLba + ((e.sizeBytes + SECTOR_SIZE - 1) / SECTOR_SIZE)
                if endSector > totalSectors {
                    warnings.append("File '\(e.path)' extent exceeds image boundary (ends at sector \(endSector) > \(totalSectors))")
                }
            }
        }

        if pvdSpaceSectors > 0 && pvdSpaceSectors > totalSectors {
            warnings.append("PVD declares \(pvdSpaceSectors) sectors, but file only contains \(totalSectors) sectors (image may be truncated)")
        } else if hasIso || hasUdf {
            checks.append("All \(entries.count) filesystem entries reside within image sector bounds")
        }

        let isRawAudioBin = !hasIso && !hasUdf && !source.isRaw2352 &&
            filename.lowercased().hasSuffix(".bin") &&
            totalBytes >= 2352 && totalBytes % 2352 == 0

        if isRawAudioBin {
            let cdDaSectors = totalBytes / 2352
            let durationMsf = AudioCdEngine.formatCdMsf(sectorOffset: cdDaSectors)
            let baseName = isoRdIfBlank(filename.substringBeforeLast("."), "Track 01")
            let audioTrack = InspectedAudioTrack(
                trackNumber: 1,
                title: baseName,
                performer: "Audio CD BIN",
                startSector: 0,
                sectorCount: cdDaSectors,
                durationMsf: durationMsf,
                binUriString: uriString
            )
            return ImageInspectionResult(
                filename: filename,
                uriString: uriString,
                imageFormat: "CD-DA Audio BIN (2352 B/sector)",
                filesystemSummary: "Red Book Audio CD (PCM 16-bit 44.1 kHz)",
                iso9660Level: nil,
                hasJoliet: false,
                hasRockRidge: false,
                udfRevision: nil,
                volumeLabel: isoRdIfBlank(filename.substringBeforeLast("."), "AUDIO_CD"),
                systemId: "CD-DA",
                publisherId: "",
                applicationId: "DiscForge Audio CD Inspector",
                totalImageBytes: totalBytes,
                sectorCount: cdDaSectors,
                sectorSize: 2352,
                fileCount: 1,
                directoryCount: 0,
                creationTimestamp: "Unspecified",
                discCapacityProfile: "Audio CD (\(durationMsf))",
                isBootable: false,
                bootDetails: nil,
                bootEntries: [],
                entries: [],
                integrity: IntegrityCheckResult(
                    isValid: true,
                    summary: "Audio CD BIN detected (\(cdDaSectors) sectors, \(durationMsf)). Attach a .CUE sheet for multi-track ripping.",
                    checks: [
                        "2352-byte aligned CD-DA PCM sector stream (\(cdDaSectors) sectors)",
                        "Ready for lossless WAV / FLAC / 320 kbps MP3 ripping"
                    ],
                    warnings: []
                ),
                isAudioCd: true,
                audioTracks: [audioTrack]
            )
        }

        if !hasIso && !hasUdf {
            warnings.append("Unrecognized optical disc volume signature (no ISO 9660 CD001 or UDF AVDP found)")
        }

        var fsParts = [String]()
        if hasIso { fsParts.append(isoLevelDetected ?? "ISO 9660") }
        if hasRockRidge { fsParts.append("Rock Ridge") }
        if hasUdf { fsParts.append(udfRevisionStr ?? "UDF") }
        let fsSummary = fsParts.isEmpty ? "Unknown / Raw Binary" : fsParts.joined(separator: " + ")

        let finalLabel: String
        if !isoRdIsBlank(jolietVolumeLabel) {
            finalLabel = jolietVolumeLabel
        } else if !isoRdIsBlank(udfVolumeLabel) {
            finalLabel = udfVolumeLabel
        } else if !isoRdIsBlank(isoVolumeLabel) {
            finalLabel = isoVolumeLabel
        } else {
            finalLabel = "UNTITLED"
        }

        let profileGuess: String
        if totalBytes <= 200_000_000 {
            profileGuess = "Mini CD / Partial Image"
        } else if totalBytes <= 750_000_000 {
            profileGuess = "CD-ROM / CD-R (650–700 MB)"
        } else if totalBytes <= 4_800_000_000 {
            profileGuess = "DVD-5 Single Layer (4.7 GB)"
        } else if totalBytes <= 8_600_000_000 {
            profileGuess = "DVD-9 Dual Layer (8.5 GB)"
        } else {
            profileGuess = "Blu-ray / Custom High-Capacity"
        }

        let isValid = (hasIso || hasUdf) && warnings.isEmpty
        let summary: String
        if isValid {
            summary = "Integrity Verified — \(checks.count) checks passed"
        } else if hasIso || hasUdf {
            summary = "Valid with \(warnings.count) warning(s)"
        } else {
            summary = "Invalid or corrupted optical disc image"
        }

        return ImageInspectionResult(
            filename: filename,
            uriString: uriString,
            imageFormat: source.isRaw2352 ? "RAW BIN (2352 B/sector)" : "Standard ISO (2048 B/sector)",
            filesystemSummary: fsSummary,
            iso9660Level: isoLevelDetected,
            hasJoliet: hasJoliet,
            hasRockRidge: hasRockRidge,
            udfRevision: udfRevisionStr,
            volumeLabel: finalLabel,
            systemId: systemId,
            publisherId: publisherId,
            applicationId: applicationId,
            totalImageBytes: totalBytes,
            sectorCount: totalSectors,
            sectorSize: physicalSectorSize,
            fileCount: fileCount,
            directoryCount: dirCount,
            creationTimestamp: isoRdIfBlank(creationTimestamp, "Unspecified"),
            discCapacityProfile: profileGuess,
            isBootable: isBootable,
            bootDetails: bootDetails,
            bootEntries: refinedBootEntries,
            entries: entries,
            integrity: IntegrityCheckResult(isValid: isValid, summary: summary, checks: checks, warnings: warnings)
        )
    }

    func inspectCueSheetWithBin(
        cueFilename: String,
        cueText: String,
        binSource: RandomAccessSectorSource?,
        binFilename: String,
        binUriString: String
    ) async throws -> ImageInspectionResult {
        let totalBytes = binSource?.totalRawBytes ?? 0
        let parsed = AudioCdEngine.parseCueSheet(cueText: cueText, totalBinBytes: totalBytes, binUriString: binUriString)
        let totalSectors = totalBytes / 2352
        let durationMsf = AudioCdEngine.formatCdMsf(sectorOffset: totalSectors)
        let hasBin = binSource != nil && totalBytes > 0

        var dataInspection: ImageInspectionResult? = nil
        if hasBin && parsed.dataTrackCount > 0, let bin = binSource {
            do {
                dataInspection = try await inspectImage(source: bin, filename: cueFilename, uriString: binUriString)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                dataInspection = nil
            }
        }

        if parsed.tracks.isEmpty, let di = dataInspection, (di.iso9660Level != nil || di.udfRevision != nil) {
            var copy = di
            copy.filename = isoRdIfBlank(cueFilename, di.filename)
            copy.imageFormat = "Data CD (.BIN + .CUE • \(parsed.firstDataTrackMode ?? "2352 B/sector"))"
            copy.cueSheetSource = cueText
            return copy
        }

        let isMixedMode = parsed.dataTrackCount > 0 && !parsed.tracks.isEmpty
        let targetBinHint = parsed.binFilename ?? isoRdIfBlank(binFilename, cueFilename.substringBeforeLast(".") + ".bin")

        var checks = [String]()
        if isMixedMode {
            checks.append("CUE sheet parsed (\(parsed.dataTrackCount) data track + \(parsed.tracks.count) audio track(s))")
        } else {
            checks.append("CUE sheet parsed (\(parsed.tracks.count) audio track(s))")
        }
        if parsed.fileCount > 1 {
            checks.append("Multi-file CUE references \(parsed.fileCount) BIN files (primary: \(targetBinHint))")
        }
        if hasBin {
            checks.append("Paired BIN stream attached: \(binFilename) (\(totalSectors) sectors, \(durationMsf))")
        }
        if let di = dataInspection, di.fileCount > 0 {
            checks.append("Data track filesystem indexed (\(di.fileCount) file(s), \(di.directoryCount) folder(s))")
        }
        var warnings = [String]()
        if !hasBin {
            warnings.append("Paired .BIN image ('\(targetBinHint)') is not attached yet. Tap 'Locate .BIN' to enable WAV / FLAC / 320k MP3 track ripping.")
        }

        let displayFilename = isoRdIfBlank(cueFilename, isoRdIfBlank(binFilename, "disc_sheet.cue"))
        var resolvedTitle = parsed.discTitle
        if isoRdIsBlank(resolvedTitle) {
            if let label = dataInspection?.volumeLabel, !isoRdIsBlank(label), label != "UNTITLED" {
                resolvedTitle = label
            } else {
                resolvedTitle = isoRdIfBlank(cueFilename.substringBeforeLast("."), "Audio CD")
            }
        }
        let modeText = parsed.firstDataTrackMode
        let formatLabel: String
        if isMixedMode {
            formatLabel = "Mixed-Mode CD (.BIN + .CUE • \(modeText ?? "DATA") + AUDIO)"
        } else if parsed.tracks.isEmpty && parsed.dataTrackCount > 0 {
            formatLabel = "Data CD (.BIN + .CUE • \(modeText ?? "MODE1/2352"))"
        } else {
            formatLabel = "Audio CD (.BIN + .CUE • 2352 B/sector)"
        }
        let fsLabel: String
        if isMixedMode, let di = dataInspection, di.iso9660Level != nil {
            fsLabel = "\(di.filesystemSummary) + Red Book Audio (\(parsed.tracks.count) tracks)"
        } else if isMixedMode {
            fsLabel = "Mixed-Mode (\(modeText ?? "DATA") + \(parsed.tracks.count) CD-DA Audio tracks)"
        } else if parsed.tracks.isEmpty && parsed.dataTrackCount > 0 {
            fsLabel = dataInspection?.filesystemSummary ?? "Data Track (\(modeText ?? "MODE1/2352"))"
        } else {
            fsLabel = "Red Book Audio CD (PCM 16-bit 44.1 kHz)"
        }

        let dataFileCount = dataInspection?.fileCount ?? 0
        let integritySummary: String
        if hasBin {
            if isMixedMode {
                integritySummary = "Mixed-Mode CD ready (\(parsed.dataTrackCount) data + \(parsed.tracks.count) audio tracks, \(durationMsf))"
            } else {
                integritySummary = "Audio CD ready (\(parsed.tracks.count) track(s), \(durationMsf))"
            }
        } else {
            integritySummary = "CUE parsed (\(parsed.tracks.count) audio, \(parsed.dataTrackCount) data track(s)) — Locate .BIN to rip"
        }

        return ImageInspectionResult(
            filename: displayFilename,
            uriString: binUriString,
            imageFormat: formatLabel,
            filesystemSummary: fsLabel,
            iso9660Level: dataInspection?.iso9660Level,
            hasJoliet: dataInspection?.hasJoliet ?? false,
            hasRockRidge: dataInspection?.hasRockRidge ?? false,
            udfRevision: dataInspection?.udfRevision,
            volumeLabel: resolvedTitle,
            systemId: isMixedMode ? "MIXED-MODE CD" : "CD-DA",
            publisherId: parsed.discPerformer,
            applicationId: hasBin ? "\(binFilename) (CUE: \(cueFilename))" : targetBinHint,
            totalImageBytes: totalBytes,
            sectorCount: totalSectors,
            sectorSize: 2352,
            fileCount: dataFileCount > 0 ? dataFileCount : parsed.tracks.count,
            directoryCount: dataInspection?.directoryCount ?? 0,
            creationTimestamp: dataInspection?.creationTimestamp ?? "Unspecified",
            discCapacityProfile: hasBin ? "CD-DA / BIN (\(durationMsf))" : "CUE Sheet (\(parsed.tracks.count) audio, \(parsed.dataTrackCount) data)",
            isBootable: dataInspection?.isBootable ?? false,
            bootDetails: dataInspection?.bootDetails,
            bootEntries: dataInspection?.bootEntries ?? [],
            entries: dataInspection?.entries ?? [],
            integrity: IntegrityCheckResult(
                isValid: hasBin && (!parsed.tracks.isEmpty || parsed.dataTrackCount > 0),
                summary: integritySummary,
                checks: checks,
                warnings: warnings
            ),
            isAudioCd: !parsed.tracks.isEmpty,
            audioTracks: parsed.tracks,
            cueSheetSource: cueText
        )
    }

    private func parseCatalogEntry(
        cat: [UInt8],
        offset: Int,
        platform: BootPlatform,
        source: RandomAccessSectorSource,
        totalSectors: Int
    ) -> InspectedBootEntry? {
        let bootFlag = Int(cat[offset])
        if bootFlag != 0x88 { return nil }
        let mediaType = Int(cat[offset + 1]) & 0x0F
        let loadSegment = BinaryPrimitives.getU16LE(buf: cat, offset: offset + 2)
        let systemType = Int(cat[offset + 4])
        let sectorCount = BinaryPrimitives.getU16LE(buf: cat, offset: offset + 6)
        let loadRba = BinaryPrimitives.getU32LE(buf: cat, offset: offset + 8)
        let emulation = BootEmulationType.allCases.first(where: { $0.code == mediaType }) ?? .noEmulation

        var hasBit = false
        var estSize: Int
        switch emulation {
        case .floppy120: estSize = 1_228_800
        case .floppy144: estSize = 1_474_560
        case .floppy288: estSize = 2_949_120
        default: estSize = max(sectorCount * 512, 2048)
        }

        if loadRba >= 1 && loadRba < totalSectors {
            if let sec0 = try? source.readSector(lba: loadRba) {
                let bitPvd = BinaryPrimitives.getU32LE(buf: sec0, offset: 8)
                let bitFile = BinaryPrimitives.getU32LE(buf: sec0, offset: 12)
                let bitLen = BinaryPrimitives.getU32LE(buf: sec0, offset: 16)
                if bitPvd == 16 && bitFile == loadRba && bitLen >= 64 && bitLen <= 64 * 1024 * 1024 {
                    hasBit = true
                    estSize = bitLen
                } else if Int(sec0[510]) == 0x55 && Int(sec0[511]) == 0xAA {
                    let bytesPerSec = BinaryPrimitives.getU16LE(buf: sec0, offset: 11)
                    let totSec16 = BinaryPrimitives.getU16LE(buf: sec0, offset: 19)
                    let totSec32 = BinaryPrimitives.getU32LE(buf: sec0, offset: 32)
                    let totalFatSectors = totSec16 > 0 ? totSec16 : totSec32
                    if bytesPerSec == 512 && totalFatSectors >= 100 && totalFatSectors <= 1_048_576 {
                        let fatBytes = totalFatSectors * 512
                        if fatBytes > estSize || sectorCount == 0 || sectorCount == 1 {
                            estSize = fatBytes
                        }
                    }
                }
            }
        }

        return InspectedBootEntry(
            platform: platform,
            emulationType: emulation,
            bootable: true,
            loadSegment: loadSegment == 0 ? 0x07C0 : loadSegment,
            systemType: systemType,
            sectorCount: sectorCount,
            bootImageLba: loadRba,
            estimatedSizeBytes: estSize,
            hasBootInfoTable: hasBit
        )
    }

    func extractEntryToStream(
        source: RandomAccessSectorSource,
        entry: InspectedDiscEntry,
        output: OutputByteStream,
        onProgress: ((Int, Int) -> Void)? = nil
    ) async throws {
        if entry.isDirectory || entry.sizeBytes == 0 { return }
        if let inline = entry.inlineData {
            try output.write(inline)
            onProgress?(inline.count, entry.sizeBytes)
            try output.flush()
            return
        }
        var buf = [UInt8](repeating: 0, count: 64 * 1024)
        var remaining = entry.sizeBytes
        var offset = 0
        while remaining > 0 {
            try Task.checkCancellation()
            let toRead = min(buf.count, remaining)
            let n = try source.readBytesAtLba(lba: entry.extentLba, offsetInExtent: offset, buffer: &buf, length: toRead)
            if n <= 0 { throw DiscForgeError.io("Unexpected EOF extracting \(entry.path)") }
            try output.write(buf, offset: 0, length: n)
            remaining -= n
            offset += n
            onProgress?(offset, entry.sizeBytes)
        }
        try output.flush()
    }

    private func traverseIsoTree(
        source: RandomAccessSectorSource,
        dirLba: Int,
        dirSize: Int,
        parentPath: String,
        isJoliet: Bool,
        hasRockRidge: Bool,
        visitedDirLbas: inout Set<Int>,
        out: inout [InspectedDiscEntry]
    ) throws {
        if !visitedDirLbas.insert(dirLba).inserted { return }
        let totalSectors = ((dirSize + SECTOR_SIZE - 1) / SECTOR_SIZE).coerceIn(1, 4096)
        var raw = [UInt8](repeating: 0, count: totalSectors * SECTOR_SIZE)
        for s in 0..<totalSectors {
            let sec = try source.readSector(lba: dirLba + s)
            raw.copyBytes(from: sec, sourceOffset: 0, destOffset: s * SECTOR_SIZE, length: SECTOR_SIZE)
        }

        var pendingChildren = [InspectedDiscEntry]()
        var pos = 0
        while pos < raw.count {
            try Task.checkCancellation()
            let recLen = Int(raw[pos])
            if recLen == 0 {
                pos = ((pos / SECTOR_SIZE) + 1) * SECTOR_SIZE
                continue
            }
            if pos + recLen > raw.count { break }
            if pos + 34 > raw.count { break }

            let extentLba = BinaryPrimitives.getU32LE(buf: raw, offset: pos + 2)
            let dataLen = BinaryPrimitives.getU32LE(buf: raw, offset: pos + 10)
            let flags = Int(raw[pos + 25])
            let isDir = (flags & 0x02) != 0
            let idLen = Int(raw[pos + 32])
            if pos + 33 + idLen > raw.count { break }

            let isSpecialDot = idLen == 1 && (raw[pos + 33] == 0x00 || raw[pos + 33] == 0x01)
            if !isSpecialDot && idLen > 0 {
                var name: String
                if isJoliet {
                    name = decodeJolietString(raw, pos + 33, idLen)
                } else {
                    name = BinaryPrimitives.decodeAscii(raw, offset: pos + 33, length: idLen)
                }
                name = name.substringBefore(";")

                if !isJoliet && hasRockRidge {
                    if let rrName = extractRockRidgeNm(raw, pos, recLen, idLen), !rrName.isEmpty {
                        name = rrName
                    }
                }

                let path = parentPath.isEmpty ? "/\(name)" : "\(parentPath)/\(name)"
                let ts = parseIso7Date(raw, pos + 18)

                if !isDir, let prev = pendingChildren.last, prev.path == path,
                   prev.extentLba + ((prev.sizeBytes + SECTOR_SIZE - 1) / SECTOR_SIZE) == extentLba {
                    var merged = prev
                    merged.sizeBytes = prev.sizeBytes + dataLen
                    pendingChildren[pendingChildren.count - 1] = merged
                } else {
                    pendingChildren.append(
                        InspectedDiscEntry(
                            path: path,
                            name: name,
                            isDirectory: isDir,
                            sizeBytes: dataLen,
                            extentLba: extentLba,
                            modifiedTimestamp: ts
                        )
                    )
                }
            }
            pos += recLen
        }

        for entry in pendingChildren {
            out.append(entry)
            if entry.isDirectory {
                try traverseIsoTree(source: source, dirLba: entry.extentLba, dirSize: entry.sizeBytes,
                                    parentPath: entry.path, isJoliet: isJoliet, hasRockRidge: hasRockRidge,
                                    visitedDirLbas: &visitedDirLbas, out: &out)
            }
        }
    }

    private func resolveUdfMetadataPartitionStart(
        source: RandomAccessSectorSource,
        physicalPartStart: Int,
        metaFeRelLba: Int
    ) -> Int {
        let absLba = physicalPartStart + metaFeRelLba
        if absLba * SECTOR_SIZE >= source.totalRawBytes { return 0 }
        guard let fe = try? source.readSector(lba: absLba) else { return 0 }
        let tagId = BinaryPrimitives.getU16LE(buf: fe, offset: 0)
        if tagId != 261 && tagId != 266 { return 0 }
        let eaLen = BinaryPrimitives.getU32LE(buf: fe, offset: tagId == 266 ? 192 : 168)
        let adLen = BinaryPrimitives.getU32LE(buf: fe, offset: tagId == 266 ? 196 : 172)
        let adOff = (tagId == 266 ? 216 : 176) + eaLen
        let adType = BinaryPrimitives.getU16LE(buf: fe, offset: 34) & 0x07
        if adOff + 8 > SECTOR_SIZE || adLen < 8 { return 0 }
        let relLoc: Int
        switch adType {
        case 0, 1:
            relLoc = BinaryPrimitives.getU32LE(buf: fe, offset: adOff + 4)
        case 2:
            relLoc = adOff + 16 <= SECTOR_SIZE ? BinaryPrimitives.getU32LE(buf: fe, offset: adOff + 12) : 0
        default:
            relLoc = 0
        }
        return relLoc > 0 ? physicalPartStart + relLoc : 0
    }

    private func traverseUdfTree(
        source: RandomAccessSectorSource,
        defaultPartStart: Int,
        logicalPartitionStarts: [Int: Int],
        fsdRelLba: Int,
        fsdPartRef: Int,
        totalSectors: Int,
        out: inout [InspectedDiscEntry]
    ) throws {
        let fsdBase = logicalPartitionStarts[fsdPartRef] ?? defaultPartStart
        let fsdAbs = fsdBase + fsdRelLba
        if fsdAbs < 0 || fsdAbs >= totalSectors { return }
        let fsdSec = try source.readSector(lba: fsdAbs)
        if BinaryPrimitives.getU16LE(buf: fsdSec, offset: 0) != 256 { return }
        let rootFeRelLba = BinaryPrimitives.getU32LE(buf: fsdSec, offset: 404)
        let rootFePartRef = BinaryPrimitives.getU16LE(buf: fsdSec, offset: 408)
        var visited = Set<UdfVisitKey>()
        try traverseUdfDir(source: source, defaultPartStart: defaultPartStart,
                           logicalPartitionStarts: logicalPartitionStarts, partRef: rootFePartRef,
                           feRelLba: rootFeRelLba, parentPath: "", totalSectors: totalSectors,
                           visited: &visited, out: &out)
    }

    private func readUdfFileEntryData(
        source: RandomAccessSectorSource,
        defaultPartStart: Int,
        logicalPartitionStarts: [Int: Int],
        partRef: Int,
        feSec: [UInt8],
        totalSectors: Int
    ) throws -> [UInt8] {
        let tagId = BinaryPrimitives.getU16LE(buf: feSec, offset: 0)
        if tagId != 261 && tagId != 266 { return [] }
        let infoLen = BinaryPrimitives.getU64LE(buf: feSec, offset: 56).coerceIn(0, 16 * 1024 * 1024)
        if infoLen == 0 { return [] }

        let eaLen = BinaryPrimitives.getU32LE(buf: feSec, offset: tagId == 266 ? 192 : 168).coerceAtLeast(0)
        let adLen = BinaryPrimitives.getU32LE(buf: feSec, offset: tagId == 266 ? 196 : 172).coerceAtLeast(0)
        let adOff = (tagId == 266 ? 216 : 176) + eaLen
        let adType = BinaryPrimitives.getU16LE(buf: feSec, offset: 34) & 0x07
        if adOff >= SECTOR_SIZE { return [] }
        let safeAdEnd = min(SECTOR_SIZE, adOff + adLen)

        if adType == 3 {
            let copyLen = min(infoLen, safeAdEnd - adOff)
            return copyLen > 0 ? feSec.copyOfRange(adOff, adOff + copyLen) : []
        }

        var out = [UInt8](repeating: 0, count: infoLen)
        var written = 0
        var p = adOff
        let step: Int
        switch adType {
        case 0: step = 8
        case 1: step = 16
        case 2: step = 20
        default: return []
        }

        let currentPartBase = logicalPartitionStarts[partRef] ?? defaultPartStart
        while p + step <= safeAdEnd && written < infoLen {
            let rawLen = BinaryPrimitives.getU32LE(buf: feSec, offset: p)
            let extType = (rawLen >> 30) & 0x03
            let extBytes = rawLen & 0x3FFF_FFFF
            if extBytes == 0 { break }

            let extRelLba: Int
            let extPartBase: Int
            switch adType {
            case 0:
                extRelLba = BinaryPrimitives.getU32LE(buf: feSec, offset: p + 4)
                extPartBase = currentPartBase
            case 1:
                extRelLba = BinaryPrimitives.getU32LE(buf: feSec, offset: p + 4)
                let targetRef = BinaryPrimitives.getU16LE(buf: feSec, offset: p + 8)
                extPartBase = logicalPartitionStarts[targetRef] ?? currentPartBase
            default:
                extRelLba = BinaryPrimitives.getU32LE(buf: feSec, offset: p + 12)
                let targetRef = BinaryPrimitives.getU16LE(buf: feSec, offset: p + 16)
                extPartBase = logicalPartitionStarts[targetRef] ?? currentPartBase
            }

            if extType == 3 {
                let nextAbs = extPartBase + extRelLba
                if nextAbs >= 0 && nextAbs < totalSectors {
                    let contSec = try source.readSector(lba: nextAbs)
                    var cp = 0
                    let contEnd = min(SECTOR_SIZE, extBytes)
                    while cp + step <= contEnd && written < infoLen {
                        let cRawLen = BinaryPrimitives.getU32LE(buf: contSec, offset: cp)
                        let cBytes = cRawLen & 0x3FFF_FFFF
                        if cBytes == 0 { break }
                        let cRelLba: Int
                        if adType == 2 {
                            cRelLba = BinaryPrimitives.getU32LE(buf: contSec, offset: cp + 12)
                        } else {
                            cRelLba = BinaryPrimitives.getU32LE(buf: contSec, offset: cp + 4)
                        }
                        let cPart: Int
                        if adType == 1 {
                            cPart = logicalPartitionStarts[BinaryPrimitives.getU16LE(buf: contSec, offset: cp + 8)] ?? extPartBase
                        } else if adType == 2 {
                            cPart = logicalPartitionStarts[BinaryPrimitives.getU16LE(buf: contSec, offset: cp + 16)] ?? extPartBase
                        } else {
                            cPart = extPartBase
                        }
                        let toCopy = min(cBytes, infoLen - written)
                        var extDone = 0
                        let sectors = (toCopy + SECTOR_SIZE - 1) / SECTOR_SIZE
                        for s in 0..<sectors {
                            let abs = cPart + cRelLba + s
                            if abs < 0 || abs >= totalSectors { break }
                            let secData = try source.readSector(lba: abs)
                            let chunk = min(SECTOR_SIZE, min(toCopy - extDone, infoLen - written))
                            if chunk <= 0 { break }
                            out.copyBytes(from: secData, sourceOffset: 0, destOffset: written, length: chunk)
                            written += chunk
                            extDone += chunk
                        }
                        cp += step
                    }
                }
                break
            } else if extType == 0 {
                let toCopy = min(extBytes, infoLen - written)
                var extDone = 0
                let sectors = (toCopy + SECTOR_SIZE - 1) / SECTOR_SIZE
                for s in 0..<sectors {
                    let abs = extPartBase + extRelLba + s
                    if abs < 0 || abs >= totalSectors { break }
                    let secData = try source.readSector(lba: abs)
                    let chunk = min(SECTOR_SIZE, min(toCopy - extDone, infoLen - written))
                    if chunk <= 0 { break }
                    out.copyBytes(from: secData, sourceOffset: 0, destOffset: written, length: chunk)
                    written += chunk
                    extDone += chunk
                }
            } else {
                let toZero = min(extBytes, infoLen - written)
                written += toZero
            }
            p += step
        }
        return written == infoLen ? out : out.copyOf(written)
    }

    private func extractFirstExtentInfo(
        defaultPartStart: Int,
        logicalPartitionStarts: [Int: Int],
        partRef: Int,
        feSec: [UInt8],
        infoLen: Int
    ) -> (lba: Int, inline: [UInt8]?) {
        if infoLen <= 0 { return (0, nil) }
        let tagId = BinaryPrimitives.getU16LE(buf: feSec, offset: 0)
        if tagId != 261 && tagId != 266 { return (0, nil) }
        let eaLen = BinaryPrimitives.getU32LE(buf: feSec, offset: tagId == 266 ? 192 : 168).coerceAtLeast(0)
        let adLen = BinaryPrimitives.getU32LE(buf: feSec, offset: tagId == 266 ? 196 : 172).coerceAtLeast(0)
        let adOff = (tagId == 266 ? 216 : 176) + eaLen
        let adType = BinaryPrimitives.getU16LE(buf: feSec, offset: 34) & 0x07
        if adOff >= SECTOR_SIZE { return (0, nil) }
        let safeEnd = min(SECTOR_SIZE, adOff + adLen)

        if adType == 3 {
            let inlineSize = min(infoLen, safeEnd - adOff)
            if inlineSize > 0 {
                return (0, feSec.copyOfRange(adOff, adOff + inlineSize))
            }
            return (0, nil)
        }
        let partBase = logicalPartitionStarts[partRef] ?? defaultPartStart
        switch adType {
        case 0:
            if adOff + 8 <= safeEnd {
                return (partBase + BinaryPrimitives.getU32LE(buf: feSec, offset: adOff + 4), nil)
            }
            return (0, nil)
        case 1:
            if adOff + 16 <= safeEnd {
                let targetRef = BinaryPrimitives.getU16LE(buf: feSec, offset: adOff + 8)
                let base = logicalPartitionStarts[targetRef] ?? partBase
                return (base + BinaryPrimitives.getU32LE(buf: feSec, offset: adOff + 4), nil)
            }
            return (0, nil)
        case 2:
            if adOff + 20 <= safeEnd {
                let targetRef = BinaryPrimitives.getU16LE(buf: feSec, offset: adOff + 16)
                let base = logicalPartitionStarts[targetRef] ?? partBase
                return (base + BinaryPrimitives.getU32LE(buf: feSec, offset: adOff + 12), nil)
            }
            return (0, nil)
        default:
            return (0, nil)
        }
    }

    private func traverseUdfDir(
        source: RandomAccessSectorSource,
        defaultPartStart: Int,
        logicalPartitionStarts: [Int: Int],
        partRef: Int,
        feRelLba: Int,
        parentPath: String,
        totalSectors: Int,
        visited: inout Set<UdfVisitKey>,
        out: inout [InspectedDiscEntry]
    ) throws {
        if !visited.insert(UdfVisitKey(partRef: partRef, feRelLba: feRelLba)).inserted { return }
        let partBase = logicalPartitionStarts[partRef] ?? defaultPartStart
        let feAbs = partBase + feRelLba
        if feAbs < 0 || feAbs >= totalSectors { return }

        let feSec = try source.readSector(lba: feAbs)
        let tagId = BinaryPrimitives.getU16LE(buf: feSec, offset: 0)
        if tagId != 261 && tagId != 266 { return }

        let fidBuf = try readUdfFileEntryData(source: source, defaultPartStart: defaultPartStart,
                                              logicalPartitionStarts: logicalPartitionStarts, partRef: partRef,
                                              feSec: feSec, totalSectors: totalSectors)
        if fidBuf.count < 38 { return }

        var pos = 0
        while pos + 38 <= fidBuf.count {
            try Task.checkCancellation()
            let fidTag = BinaryPrimitives.getU16LE(buf: fidBuf, offset: pos)
            if fidTag == 0 {
                let nextSec = ((pos / SECTOR_SIZE) + 1) * SECTOR_SIZE
                if nextSec > pos && nextSec + 38 <= fidBuf.count {
                    pos = nextSec
                    continue
                }
                break
            }
            if fidTag != 257 { break }
            let chars = Int(fidBuf[pos + 18])
            let idLen = Int(fidBuf[pos + 19])
            let childFeRelLba = BinaryPrimitives.getU32LE(buf: fidBuf, offset: pos + 24)
            let childPartRef = BinaryPrimitives.getU16LE(buf: fidBuf, offset: pos + 28)
            let implLen = BinaryPrimitives.getU16LE(buf: fidBuf, offset: pos + 36)
            let isParent = (chars & 0x08) != 0
            let isDeleted = (chars & 0x04) != 0
            let isDir = (chars & 0x02) != 0

            let rawLen = 38 + implLen + idLen
            let paddedLen = (rawLen + 3) & ~3
            if paddedLen <= 0 || pos + rawLen > fidBuf.count { break }

            if !isParent && !isDeleted && idLen > 0 {
                let name = BinaryPrimitives.decodeUdfCs0(bytes: fidBuf, offset: pos + 38 + implLen, length: idLen)
                if !name.isEmpty {
                    let path = parentPath.isEmpty ? "/\(name)" : "\(parentPath)/\(name)"
                    let childBase = logicalPartitionStarts[childPartRef] ?? defaultPartStart
                    let childFeAbs = childBase + childFeRelLba
                    if childFeAbs >= 0 && childFeAbs < totalSectors {
                        let childFe = try source.readSector(lba: childFeAbs)
                        let childInfoLen = BinaryPrimitives.getU64LE(buf: childFe, offset: 56)
                        var extentAbsLba = 0
                        var inlineData: [UInt8]? = nil
                        if !isDir {
                            let info = extractFirstExtentInfo(defaultPartStart: defaultPartStart,
                                                              logicalPartitionStarts: logicalPartitionStarts,
                                                              partRef: childPartRef, feSec: childFe, infoLen: childInfoLen)
                            extentAbsLba = info.lba
                            inlineData = info.inline
                        }

                        out.append(
                            InspectedDiscEntry(
                                path: path,
                                name: name,
                                isDirectory: isDir,
                                sizeBytes: childInfoLen,
                                extentLba: extentAbsLba,
                                modifiedTimestamp: "",
                                inlineData: inlineData
                            )
                        )
                        if isDir {
                            try traverseUdfDir(source: source, defaultPartStart: defaultPartStart,
                                               logicalPartitionStarts: logicalPartitionStarts, partRef: childPartRef,
                                               feRelLba: childFeRelLba, parentPath: path, totalSectors: totalSectors,
                                               visited: &visited, out: &out)
                        }
                    }
                }
            }
            pos += paddedLen
        }
    }

    private func verifyUdfTag(_ buf: [UInt8], _ offset: Int, _ expectedLba: Int) -> Bool {
        var sum = 0
        for i in 0..<16 where i != 4 {
            sum = (sum + Int(buf[offset + i])) & 0xFF
        }
        if sum != Int(buf[offset + 4]) { return false }
        let tagLoc = BinaryPrimitives.getU32LE(buf: buf, offset: offset + 12)
        if tagLoc != expectedLba { return false }
        let crc = BinaryPrimitives.getU16LE(buf: buf, offset: offset + 8)
        let crcLen = BinaryPrimitives.getU16LE(buf: buf, offset: offset + 10)
        if crcLen > 0 && offset + 16 + crcLen <= buf.count {
            let computed = BinaryPrimitives.udfCrc16(buf: buf, offset: offset + 16, length: crcLen)
            return computed == crc
        }
        return true
    }

    private func extractRockRidgeNm(_ raw: [UInt8], _ recStart: Int, _ recLen: Int, _ idLen: Int) -> String? {
        var p = recStart + 33 + idLen + (idLen % 2 == 0 ? 1 : 0)
        let end = min(recStart + recLen, raw.count)
        while p + 4 <= end {
            let sig1 = Int(raw[p])
            let sig2 = Int(raw[p + 1])
            let entryLen = Int(raw[p + 2])
            if entryLen < 4 || p + entryLen > end { break }
            if sig1 == 0x4E && sig2 == 0x4D && entryLen > 5 { // 'N' 'M'
                return BinaryPrimitives.decodeUtf8(raw, offset: p + 5, length: entryLen - 5)
            }
            p += entryLen
        }
        return nil
    }

    private func decodeJolietString(_ buf: [UInt8], _ offset: Int, _ len: Int) -> String {
        let evenLen = len - (len % 2)
        return BinaryPrimitives.decodeUtf16BE(buf, offset: offset, length: evenLen)
            .trimmingCharacters(inString: "\u{0000} ")
    }

    private func parseIso17Date(_ buf: [UInt8], _ offset: Int) -> String {
        let raw = BinaryPrimitives.decodeAscii(buf, offset: offset, length: 14)
        let chars = Array(raw)
        if chars.count < 14 || chars.contains(where: { !($0.isASCII && $0.isNumber) }) { return "" }
        func part(_ a: Int, _ b: Int) -> String { return String(chars[a..<b]) }
        return "\(part(0, 4))-\(part(4, 6))-\(part(6, 8)) \(part(8, 10)):\(part(10, 12)):\(part(12, 14)) UTC"
    }

    private func parseIso7Date(_ buf: [UInt8], _ offset: Int) -> String {
        let year = 1900 + Int(buf[offset])
        let month = Int(buf[offset + 1])
        let day = Int(buf[offset + 2])
        let hour = Int(buf[offset + 3])
        let minute = Int(buf[offset + 4])
        let sec = Int(buf[offset + 5])
        return String(format: "%04ld-%02ld-%02ld %02ld:%02ld:%02ld", year, month, day, hour, minute, sec)
    }

    private func detectIsoLevel(_ entries: [InspectedDiscEntry]) -> String {
        let hasMultiExtentOrLong = entries.contains(where: { $0.name.utf16.count > 12 })
        return hasMultiExtentOrLong ? "ISO 9660 Level 2/3" : "ISO 9660 Level 1"
    }

    func openExtentStream(source: RandomAccessSectorSource, extentLba: Int, sizeBytes: Int) -> InputByteStream {
        return ExtentInputStream(source: source, extentLba: extentLba, sizeBytes: sizeBytes)
    }

    func computeChecksums(url: URL) async throws -> ImageChecksumResult {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let ins = try FileInputByteStream(url: url)
        defer { ins.close() }

        var md5 = Insecure.MD5()
        var sha1 = Insecure.SHA1()
        var sha256 = SHA256()
        var total = 0
        while true {
            try Task.checkCancellation()
            let chunk = try ins.read(maxLength: 64 * 1024)
            if chunk.isEmpty { break }
            let data = Data(chunk)
            md5.update(data: data)
            sha1.update(data: data)
            sha256.update(data: data)
            total += chunk.count
        }
        return ImageChecksumResult(
            md5: Array(md5.finalize()).toHex(),
            sha1: Array(sha1.finalize()).toHex(),
            sha256: Array(sha256.finalize()).toHex(),
            byteCount: total
        )
    }
}
