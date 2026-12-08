import Foundation

enum CapacityCalculator {

    static func calculate(
        root: DiscFolder,
        fsConfig: FileSystemConfig,
        capacityConfig: DiscCapacityConfig,
        bootConfig: BootConfig
    ) -> DiscCapacityStats {
        var fileCount = 0
        var folderCount = 0
        var usedDataBytes = 0
        var dataSectors = 0

        let userSectorSize = capacityConfig.sectorMode.userDataBytes
        let physicalSectorSize = capacityConfig.sectorMode.physicalSectorBytes

        func traverse(_ folder: DiscFolder) {
            for child in folder.children {
                switch child {
                case .folder(let sub):
                    folderCount += 1
                    traverse(sub)
                case .file(let file):
                    fileCount += 1
                    let fileSize = file.source.sizeBytes
                    if capacityConfig.sectorMode == .audio2352 {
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
        traverse(root)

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
