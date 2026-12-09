import Foundation

enum CapacityCalculator {

    static func calculate(
        root: DiscFolder,
        fsConfig: FileSystemConfig,
        capacityConfig: DiscCapacityConfig,
        bootConfig: BootConfig,
        isMixedAudioDataProject: Bool = false
    ) -> DiscCapacityStats {
        var fileCount = 0
        var folderCount = 0
        var usedDataBytes = 0
        var dataSectors = 0

        let userSectorSize = capacityConfig.sectorMode.userDataBytes
        let physicalSectorSize = capacityConfig.sectorMode.physicalSectorBytes

        func isAudioTrackContext(_ folder: DiscFolder, _ file: DiscFile) -> Bool {
            if capacityConfig.sectorMode == .audio2352 {
                return DiscFormatRules.isAudioTrackExtension(ext: file.fileExtension)
                    || folder.id == "root"
                    || folder.name.caseInsensitiveCompare("AUDIO_TRACKS") == .orderedSame
            }
            if isMixedAudioDataProject && folder.name.caseInsensitiveCompare("AUDIO_TRACKS") == .orderedSame {
                return true
            }
            return false
        }

        func traverse(_ folder: DiscFolder, inAudioFolder: Bool) {
            let hereAudioFolder = inAudioFolder || folder.name.caseInsensitiveCompare("AUDIO_TRACKS") == .orderedSame
            for child in folder.children {
                switch child {
                case .folder(let sub):
                    folderCount += 1
                    traverse(sub, inAudioFolder: hereAudioFolder)
                case .file(let file):
                    fileCount += 1
                    let fileSize = file.source.sizeBytes
                    if (hereAudioFolder && isMixedAudioDataProject) || isAudioTrackContext(folder, file) {
                        let sectors = AudioCdEngine.estimateAudioCdTrackSectors(file: file)
                        let pcmBytes = sectors * AudioCdEngine.CD_SECTOR_SIZE
                        usedDataBytes += pcmBytes
                        dataSectors += sectors
                    } else {
                        usedDataBytes += fileSize
                        if fileSize > 0 {
                            dataSectors += (fileSize + userSectorSize - 1) / userSectorSize
                        }
                    }
                }
            }
        }
        traverse(root, inAudioFolder: false)

        let totalDirCount = 1 + folderCount
        // System area (16 sectors) + Volume Descriptors (2..4 sectors)
        var metadataSectors = 18

        if fsConfig.usesIso9660 {
            // Path tables (L + M) + Directory records (~1 sector per folder + extra per 30 entries)
            let estimatedDirSectors = totalDirCount + ((fileCount + totalDirCount) / 28)
            metadataSectors += 2 + estimatedDirSectors
        }
        if fsConfig.usesJoliet {
            let estimatedJolietDirSectors = totalDirCount + ((fileCount + totalDirCount) / 18)
            metadataSectors += 3 + estimatedJolietDirSectors
        }
        if fsConfig.usesUdf {
            // VRS(3) + Main VDS(16) + Reserve VDS(16) + LVID(2) + AVDP(2) + FSD(2) + FE per file/dir
            // UDF minimum anchor at LBA 256 ensures minimum 257 sectors when UDF is active
            metadataSectors += 45 + totalDirCount + fileCount
        }
        if bootConfig.enabled && bootConfig.bootImageSource != nil {
            let bootSectors = ((bootConfig.bootImageSize + userSectorSize - 1) / userSectorSize).coerceAtLeast(1)
            var efiSectors = 0
            if bootConfig.secondaryEfiSource != nil {
                efiSectors = ((bootConfig.secondaryEfiSize + userSectorSize - 1) / userSectorSize).coerceAtLeast(1)
            }
            metadataSectors += 2 + bootSectors + efiSectors
        }
        if isMixedAudioDataProject {
            // Track 01 Yellow Book lead-out/pregap buffer before Track 02 audio
            metadataSectors += 150
        }

        let rawImageSectors: Int
        if fsConfig.usesUdf {
            rawImageSectors = max(258, metadataSectors + dataSectors + 2)
        } else {
            rawImageSectors = max(20, metadataSectors + dataSectors)
        }

        let finalImageSectors: Int
        if capacityConfig.fullCapacityPadding {
            finalImageSectors = max(rawImageSectors, capacityConfig.totalSectors)
        } else {
            finalImageSectors = rawImageSectors
        }

        let metadataOverheadBytes = metadataSectors * physicalSectorSize
        let estimatedImageBytes = finalImageSectors * physicalSectorSize
        let totalCapacityBytes = capacityConfig.totalUserCapacityBytes
        let unpaddedPayloadPlusMeta = rawImageSectors * userSectorSize
        let availableBytes = (totalCapacityBytes - unpaddedPayloadPlusMeta).coerceAtLeast(0)
        var percentConsumed: Float = 0
        if totalCapacityBytes > 0 {
            let ratio = (Double(unpaddedPayloadPlusMeta) / Double(totalCapacityBytes)) * 100.0
            percentConsumed = Float(ratio).coerceIn(0, 100)
        }

        return DiscCapacityStats(
            totalCapacityBytes: totalCapacityBytes,
            usedDataBytes: usedDataBytes,
            metadataOverheadBytes: metadataOverheadBytes,
            estimatedImageBytes: estimatedImageBytes,
            availableCapacityBytes: availableBytes,
            fileCount: fileCount,
            folderCount: folderCount,
            totalSectorsRequired: rawImageSectors,
            discTotalSectors: capacityConfig.totalSectors,
            percentConsumed: percentConsumed,
            exceedsCapacity: rawImageSectors > capacityConfig.totalSectors
        )
    }

    private static let highlyCompressibleExts: Set<String> = [
        "TXT", "LOG", "CSV", "TSV", "JSON", "XML", "YAML", "YML", "HTML", "HTM",
        "CSS", "JS", "TS", "KT", "KTS", "JAVA", "C", "CPP", "CC", "H", "HPP",
        "PY", "SH", "BAT", "CMD", "PS1", "INI", "CFG", "CONF", "INF", "CUE",
        "MDS", "MD", "SQL", "SVG", "ASM", "REG", "PROPERTIES", "PRO", "M3U"
    ]
    private static let moderatelyCompressibleExts: Set<String> = [
        "EXE", "DLL", "SYS", "COM", "BIN", "IMG", "IMA", "VHD", "ISO", "MDF",
        "BMP", "WAV", "AIFF", "AIF", "TGA", "TIFF", "TIF", "DOC", "XLS", "PPT",
        "TAR", "SO", "O", "A", "ELF", "ROM", "BIF", "EFI"
    ]
    private static let lightlyCompressibleExts: Set<String> = ["PDF", "RTF", "ICS", "EML"]
    private static let alreadyCompressedExts: Set<String> = [
        "ZIP", "7Z", "RAR", "GZ", "TGZ", "BZ2", "XZ", "ZST", "CAB", "IMZ",
        "MP3", "AAC", "M4A", "OGG", "OPUS", "WMA", "FLAC", "MP4", "MKV",
        "AVI", "MOV", "WEBM", "M4V", "MPG", "MPEG", "VOB", "DAT", "M2V",
        "JPG", "JPEG", "PNG", "WEBP", "GIF", "HEIC", "DMG", "PAK", "PK3",
        "PK4", "APK", "JAR", "AAR", "DOCX", "XLSX", "PPTX", "ODT", "ODS"
    ]

    static func estimateCompression(
        root: DiscFolder,
        sectorMode: SectorMode,
        manualRatioPercent: Int? = nil,
        isMixedAudioDataProject: Bool = false
    ) -> DiscCompressionEstimate {
        var originalBytes = 0
        var estCompressed = 0.0
        var compressibleBytes = 0
        var incompressibleBytes = 0

        func walk(_ folder: DiscFolder, inAudioFolder: Bool) {
            let hereAudio = inAudioFolder || folder.name.caseInsensitiveCompare("AUDIO_TRACKS") == .orderedSame
            for child in folder.children {
                switch child {
                case .folder(let sub):
                    walk(sub, inAudioFolder: hereAudio)
                case .file(let file):
                    let isAudioTrack =
                        (sectorMode == .audio2352 && (DiscFormatRules.isAudioTrackExtension(ext: file.fileExtension) || folder.id == "root"))
                        || (isMixedAudioDataProject && hereAudio)
                    if isAudioTrack {
                        let sectors = AudioCdEngine.estimateAudioCdTrackSectors(file: file)
                        let pcmBytes = sectors * AudioCdEngine.CD_SECTOR_SIZE
                        originalBytes += pcmBytes
                        // Uncompressed 16-bit PCM typically compresses to ~55% (FLAC / lossless)
                        estCompressed += Double(pcmBytes) * 0.55
                        compressibleBytes += pcmBytes
                    } else {
                        let size = file.source.sizeBytes
                        if size > 0 {
                            originalBytes += size
                            let ext = file.fileExtension.uppercased()
                            let factor: Double
                            if highlyCompressibleExts.contains(ext) {
                                factor = 0.25
                            } else if moderatelyCompressibleExts.contains(ext) {
                                factor = 0.52
                            } else if lightlyCompressibleExts.contains(ext) {
                                factor = 0.80
                            } else if alreadyCompressedExts.contains(ext) {
                                factor = 0.98
                            } else {
                                factor = 0.72
                            }
                            estCompressed += Double(size) * factor
                            if factor <= 0.75 {
                                compressibleBytes += size
                            } else {
                                incompressibleBytes += size
                            }
                        }
                    }
                }
            }
        }
        walk(root, inAudioFolder: false)

        if let manual = manualRatioPercent {
            let clampedManual = min(max(manual, 1), 100)
            let compressed: Int
            if originalBytes > 0 {
                let raw = Int(Double(originalBytes) * Double(clampedManual) / 100.0)
                compressed = min(max(raw, 1), originalBytes)
            } else {
                compressed = 0
            }
            let savings = Double(100 - clampedManual)
            let savingsText = String(format: "%.1f", savings)
            let note: String
            if originalBytes > 0 {
                note = "Manual compression ratio set to \(clampedManual)% (\(savingsText)% target size reduction applied to payload)."
            } else {
                note = "Manual compression ratio set to \(clampedManual)% (\(savingsText)% reduction) — add files to apply to disc payload."
            }
            return DiscCompressionEstimate(
                originalBytes: originalBytes,
                estimatedCompressedBytes: compressed,
                compressionRatioPercent: Double(clampedManual),
                spaceSavingsPercent: savings,
                compressibleBytes: compressibleBytes,
                incompressibleBytes: incompressibleBytes,
                dominantContentNote: note,
                isManualOverride: true,
                manualRatioPercent: clampedManual
            )
        }

        if originalBytes <= 0 {
            return DiscCompressionEstimate(
                originalBytes: 0,
                estimatedCompressedBytes: 0,
                compressionRatioPercent: 0,
                spaceSavingsPercent: 0,
                compressibleBytes: 0,
                incompressibleBytes: 0,
                dominantContentNote: "Depends heavily on what is inside the disc image rather than the .ISO format itself — add files to estimate."
            )
        }

        let compressedBytes = min(max(Int(estCompressed), 1), originalBytes)
        let ratioPercent = min(max((Double(compressedBytes) / Double(originalBytes)) * 100.0, 1.0), 100.0)
        let savingsPercent = min(max(100.0 - ratioPercent, 0.0), 99.0)

        let note: String
        if savingsPercent >= 45.0 {
            note = "High compressibility — payload is mostly text, scripts, executables, disk images, or uncompressed PCM."
        } else if savingsPercent >= 15.0 {
            note = "Mixed payload — contains both compressible data and pre-compressed media/archives."
        } else {
            note = "Low compressibility — payload is mostly pre-compressed video, audio, images, or ZIP/7z archives (near 1:1 inside .ISO)."
        }

        return DiscCompressionEstimate(
            originalBytes: originalBytes,
            estimatedCompressedBytes: compressedBytes,
            compressionRatioPercent: ratioPercent,
            spaceSavingsPercent: savingsPercent,
            compressibleBytes: compressibleBytes,
            incompressibleBytes: incompressibleBytes,
            dominantContentNote: note
        )
    }

    static func calculateLoadedDiscDetails(
        inspected: ImageInspectionResult,
        targetDiscOverride: OpticalDiscType? = nil
    ) -> LoadedDiscDetailsSummary {
        let hasBdTree = inspected.entries.contains {
            $0.path.lowercased().hasPrefix("/bdmv") || $0.path.lowercased().hasPrefix("/aacs")
        }
        let hasDvdTree = inspected.entries.contains {
            $0.path.lowercased().hasPrefix("/video_ts") || $0.path.lowercased().hasPrefix("/audio_ts")
        }
        let detectedType: OpticalDiscType
        if inspected.isAudioCd && inspected.entries.isEmpty {
            detectedType = .audioCd
        } else if hasBdTree || inspected.totalImageBytes > 8_600_000_000 {
            detectedType = .bluray
        } else if inspected.totalImageBytes > 4_800_000_000 {
            detectedType = .dvdDl
        } else if hasDvdTree
                    || inspected.totalImageBytes > 750_000_000
                    || (inspected.udfRevision != nil && !inspected.hasJoliet && inspected.iso9660Level == nil) {
            detectedType = .dvd
        } else if inspected.totalImageBytes >= 660_000_000 && inspected.totalImageBytes <= 682_000_000 {
            detectedType = .cdRom
        } else {
            detectedType = .cdR
        }

        let effectiveType = targetDiscOverride ?? detectedType
        let userSectorBytes: Int
        if effectiveType == .audioCd || (inspected.sectorSize == 2352 && inspected.isAudioCd) {
            userSectorBytes = 2352
        } else {
            userSectorBytes = 2048
        }
        let presetSectors = effectiveType.standardPreset.defaultSectors
        let nominalCapacityBytes = presetSectors * userSectorBytes

        let actualImageBytes = max(inspected.totalImageBytes, 0)
        let fileBytes = inspected.entries.filter { !$0.isDirectory }.reduce(0) { $0 + max($1.sizeBytes, 0) }
        let payloadBytes: Int
        if inspected.isAudioCd && !inspected.audioTracks.isEmpty {
            payloadBytes = inspected.audioTracks.reduce(0) { $0 + max($1.sectorCount, 0) * 2352 } + fileBytes
        } else {
            payloadBytes = fileBytes
        }

        let lowBound = Int(Double(nominalCapacityBytes) * 0.95)
        let highBound = Int(Double(nominalCapacityBytes) * 1.05)
        let isFullCapacityDump = actualImageBytes >= lowBound && actualImageBytes <= highBound
            && payloadBytes > 0
            && payloadBytes < Int(Double(actualImageBytes) * 0.95)

        let usedBytes = isFullCapacityDump ? payloadBytes : actualImageBytes

        let finalCapacityBytes: Int
        let finalCapacitySectors: Int
        let exceeds: Bool
        if actualImageBytes > nominalCapacityBytes && targetDiscOverride == nil {
            finalCapacityBytes = actualImageBytes
            finalCapacitySectors = max(inspected.sectorCount, actualImageBytes / userSectorBytes)
            exceeds = false
        } else {
            finalCapacityBytes = nominalCapacityBytes
            finalCapacitySectors = presetSectors
            exceeds = usedBytes > nominalCapacityBytes
        }

        let remainingBytes = max(finalCapacityBytes - usedBytes, 0)
        let percentUsed: Double
        if finalCapacityBytes > 0 {
            percentUsed = min(max((Double(usedBytes) / Double(finalCapacityBytes)) * 100.0, 0.0), 100.0)
        } else {
            percentUsed = 0
        }

        return LoadedDiscDetailsSummary(
            discType: effectiveType,
            discTypeDisplay: effectiveType.label,
            standardCapacityBytes: finalCapacityBytes,
            totalSectorsCapacity: finalCapacitySectors,
            usedSpaceBytes: usedBytes,
            payloadContentBytes: payloadBytes,
            remainingFreeBytes: remainingBytes,
            percentUsed: percentUsed,
            exceedsStandardCapacity: exceeds,
            isFullCapacityDump: isFullCapacityDump,
            volumeLabel: inspected.volumeLabel,
            filesystemSummary: inspected.filesystemSummary,
            sectorSize: inspected.sectorSize,
            imageFormat: inspected.imageFormat
        )
    }

    static func formatBytes(bytes: Int) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        let kb = Double(bytes) / 1024.0
        if kb < 1024.0 { return String(format: "%.1f KB", kb) }
        let mb = kb / 1024.0
        if mb < 1024.0 { return String(format: "%.2f MB", mb) }
        let gb = mb / 1024.0
        return String(format: "%.2f GB", gb)
    }
}
