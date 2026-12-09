import Foundation

enum TemplateRepository {

    static let allTemplates: [DiscTemplateSpec] = [
        // CD Templates
        DiscTemplateSpec(
            id: .blankDataCd,
            title: "Blank Data CD",
            subtitle: "ISO 9660 + Joliet \u{2022} 700 MB",
            description: "Empty ISO 9660 Level 2 project with optional Joliet long filenames and custom volume label.",
            category: .cd,
            defaultFileSystem: FileSystemConfig(
                preset: .iso9660Joliet,
                isoLevel: .level2,
                includeJoliet: true
            ),
            defaultCapacity: DiscCapacityConfig(
                mediaPreset: .cdR700,
                totalSectors: DiscMediaPreset.cdR700.defaultSectors
            ),
            defaultVolumeLabel: "DATA_CD"
        ),
        DiscTemplateSpec(
            id: .blankCdRom,
            title: "Blank CD-ROM",
            subtitle: "ISO 9660 L1/L2/L3 \u{2022} 650 MB",
            description: "Classic CD-ROM layout supporting strict Level 1 (8.3), Level 2 (31 chars), or Level 3.",
            category: .cd,
            defaultFileSystem: FileSystemConfig(
                preset: .iso9660,
                isoLevel: .level1,
                includeJoliet: false
            ),
            defaultCapacity: DiscCapacityConfig(
                mediaPreset: .cdRom650,
                totalSectors: DiscMediaPreset.cdRom650.defaultSectors
            ),
            defaultVolumeLabel: "CDROM_DISC"
        ),
        DiscTemplateSpec(
            id: .vcd20,
            title: "Video CD (VCD 2.0)",
            subtitle: "Bundled VCD Archive \u{2022} Mode 2 XA \u{2022} .mpg/.mpeg/.dat/.avi/.m2v",
            description: "Loads the bundled VCD starter archive (VCD/, EXT/, MPEGAV/, SEGMENT/, CDI/) with INFO.VCD & ENTRIES.VCD generation.",
            category: .cd,
            defaultFileSystem: FileSystemConfig(
                preset: .iso9660,
                isoLevel: .level1,
                includeJoliet: false,
                outputFormat: .binCue,
                sectorMode: .mode2Form2_2324
            ),
            defaultCapacity: DiscCapacityConfig(
                mediaPreset: .cdR700,
                totalSectors: DiscMediaPreset.cdR700.defaultSectors,
                sectorMode: .mode2Form2_2324
            ),
            defaultVolumeLabel: "VIDEOCD_20",
            complianceNote: "Supported formats for VCD / Super Audio CD: .mpg, .mpeg, .dat, .avi, .m2v. Output Mode 2/XA BIN+CUE for hardware players.",
            supportsLegacyAutorunToggle: true
        ),
        DiscTemplateSpec(
            id: .svcd,
            title: "Super Video CD / Super Audio CD",
            subtitle: "SVCD/ + MPEG2/ \u{2022} Mode 2 XA \u{2022} .mpg/.mpeg/.dat/.avi/.m2v",
            description: "Super Video CD / Super Audio CD directory structure (SVCD/, MPEG2/, EXT/, SEGMENT/) prepared for video/audio stream imports.",
            category: .cd,
            defaultFileSystem: FileSystemConfig(
                preset: .iso9660,
                isoLevel: .level1,
                includeJoliet: false,
                outputFormat: .binCue,
                sectorMode: .mode2Form2_2324
            ),
            defaultCapacity: DiscCapacityConfig(
                mediaPreset: .cdR700,
                totalSectors: DiscMediaPreset.cdR700.defaultSectors,
                sectorMode: .mode2Form2_2324
            ),
            defaultVolumeLabel: "SUPER_VCD",
            complianceNote: "Supported formats: .mpg, .mpeg, .dat, .avi, .m2v. Produces Mode 2/XA BIN+CUE sectors & editable .CUE sheet."
        ),
        DiscTemplateSpec(
            id: .audioCd,
            title: "Audio CD (CD-DA) Enhanced",
            subtitle: "Playable .BIN/.CUE \u{2022} CD-TEXT, Subcodes & Optional CD-Extra",
            description: "Enhanced Red Book Audio CD creator outputting .BIN/.CUE with full CD-TEXT, Q-subcodes, pregap control, and optional CD-Extra data session. Native .wav + offline conversion from .mp3, .aiff, .m4a, .wma, .flac & .ogg.",
            category: .cd,
            defaultFileSystem: FileSystemConfig(
                preset: .iso9660,
                isoLevel: .level1,
                includeJoliet: false,
                outputFormat: .binCue,
                sectorMode: .audio2352
            ),
            defaultCapacity: DiscCapacityConfig(
                mediaPreset: .cdR700,
                totalSectors: DiscMediaPreset.cdR700.defaultSectors,
                sectorMode: .audio2352
            ),
            defaultVolumeLabel: "MY_ALBUM",
            complianceNote: "Enhanced Audio CD: supports 16-bit 44.1 kHz WAV and auto-converted MP3/AIFF/M4A/WMA/FLAC/OGG tracks, extended CD-TEXT (Composer/Arranger/Message), ISRC/MCN subcodes, gapless or 2s pauses, and optional CD-Extra data track."
        ),
        DiscTemplateSpec(
            id: .audioDataCd,
            title: "Audio / Data CD Project",
            subtitle: "Mixed-Mode CD \u{2022} Track 01 Data + Tracks 02..N Audio (.BIN/.CUE)",
            description: "Mixed-Mode optical project combining Track 01 ISO 9660/Joliet DATA/ files & folders with Red Book AUDIO_TRACKS/ into a unified .BIN/.CUE image.",
            category: .cd,
            defaultFileSystem: FileSystemConfig(
                preset: .iso9660Joliet,
                isoLevel: .level2,
                includeJoliet: true,
                outputFormat: .binCue,
                sectorMode: .mode1_2048
            ),
            defaultCapacity: DiscCapacityConfig(
                mediaPreset: .cdR700,
                totalSectors: DiscMediaPreset.cdR700.defaultSectors
            ),
            defaultVolumeLabel: "MIXED_CD",
            complianceNote: "Mixed-Mode CD: Add data files/folders to DATA/ (Track 01) and music tracks to AUDIO_TRACKS/ (Tracks 02..N) to generate a compliant .BIN + .CUE image."
        ),

        // DVD Templates
        DiscTemplateSpec(
            id: .blankDvd,
            title: "Blank DVD",
            subtitle: "UDF 2.01 / Bridge \u{2022} 4.7 GB",
            description: "Empty UDF or ISO 9660/UDF Bridge DVD-5 layout with configurable disc capacity.",
            category: .dvd,
            defaultFileSystem: FileSystemConfig(
                preset: .udfOnly,
                includeUdf: true,
                udfRevision: .rev201
            ),
            defaultCapacity: DiscCapacityConfig(
                mediaPreset: .dvd5,
                totalSectors: DiscMediaPreset.dvd5.defaultSectors
            ),
            defaultVolumeLabel: "BLANK_DVD"
        ),
        DiscTemplateSpec(
            id: .dvdDataDisc,
            title: "DVD Data Disc",
            subtitle: "UDF 2.01 + ISO Bridge \u{2022} 4.7 GB",
            description: "Universal DVD data disc with UDF 2.01 + ISO 9660 + Joliet compatibility.",
            category: .dvd,
            defaultFileSystem: FileSystemConfig(
                preset: .iso9660JolietUdf,
                isoLevel: .level3,
                includeJoliet: true,
                includeUdf: true,
                udfRevision: .rev201
            ),
            defaultCapacity: DiscCapacityConfig(
                mediaPreset: .dvd5,
                totalSectors: DiscMediaPreset.dvd5.defaultSectors
            ),
            defaultVolumeLabel: "DVD_DATA"
        ),
        DiscTemplateSpec(
            id: .dvdVideo,
            title: "DVD-Video / DVD-Audio",
            subtitle: "VIDEO_TS + AUDIO_TS \u{2022} .mpg/.mpeg/.vob/.m2v \u{2022} UDF 1.02",
            description: "DVD-Video & DVD-Audio template with VIDEO_TS/ and AUDIO_TS/ on a UDF 1.02 + ISO 9660 Bridge filesystem.",
            category: .dvd,
            defaultFileSystem: FileSystemConfig(
                preset: .udfBridge,
                isoLevel: .level1,
                includeJoliet: false,
                includeUdf: true,
                udfRevision: .rev102
            ),
            defaultCapacity: DiscCapacityConfig(
                mediaPreset: .dvd5,
                totalSectors: DiscMediaPreset.dvd5.defaultSectors
            ),
            defaultVolumeLabel: "DVD_VIDEO",
            complianceNote: "Supported DVD-Video / DVD-Audio formats: .mpg, .mpeg, .vob, .m2v (plus authored .ifo, .bup, .aob inside VIDEO_TS/ or AUDIO_TS/)."
        ),
        DiscTemplateSpec(
            id: .bootableDvd,
            title: "Bootable DVD",
            subtitle: "El Torito + UDF Bridge \u{2022} 4.7 GB",
            description: "Bootable DVD image with El Torito boot catalog configuration and ISO/UDF Bridge.",
            category: .dvd,
            defaultFileSystem: FileSystemConfig(
                preset: .iso9660JolietUdf,
                isoLevel: .level2,
                includeJoliet: true,
                includeUdf: true,
                udfRevision: .rev102
            ),
            defaultCapacity: DiscCapacityConfig(
                mediaPreset: .dvd5,
                totalSectors: DiscMediaPreset.dvd5.defaultSectors
            ),
            defaultVolumeLabel: "BOOT_DVD"
        ),

        // Special & High-Capacity Templates
        DiscTemplateSpec(
            id: .bootableDataCd,
            title: "Bootable Data CD",
            subtitle: "El Torito + ISO 9660 \u{2022} 700 MB",
            description: "Bootable 700 MB CD-R preset with El Torito boot catalog support.",
            category: .special,
            defaultFileSystem: FileSystemConfig(
                preset: .iso9660Joliet,
                isoLevel: .level2,
                includeJoliet: true
            ),
            defaultCapacity: DiscCapacityConfig(
                mediaPreset: .cdR700,
                totalSectors: DiscMediaPreset.cdR700.defaultSectors
            ),
            defaultVolumeLabel: "BOOT_CD"
        ),
        DiscTemplateSpec(
            id: .bootableDataDvd,
            title: "Bootable Data DVD",
            subtitle: "El Torito + ISO/UDF \u{2022} 8.5 GB",
            description: "Dual-layer DVD-9 bootable data image supporting large payloads and UEFI/BIOS boot images.",
            category: .special,
            defaultFileSystem: FileSystemConfig(
                preset: .iso9660JolietUdf,
                isoLevel: .level3,
                includeJoliet: true,
                includeUdf: true,
                udfRevision: .rev102
            ),
            defaultCapacity: DiscCapacityConfig(
                mediaPreset: .dvd9,
                totalSectors: DiscMediaPreset.dvd9.defaultSectors
            ),
            defaultVolumeLabel: "BOOT_DVD9"
        ),
        DiscTemplateSpec(
            id: .mixedDataDisc,
            title: "Mixed Data Disc",
            subtitle: "ISO + Joliet + Rock Ridge + UDF",
            description: "Maximum cross-OS compatibility with Windows, macOS, and Linux POSIX metadata.",
            category: .special,
            defaultFileSystem: FileSystemConfig(
                preset: .iso9660JolietUdf,
                isoLevel: .level3,
                includeJoliet: true,
                includeRockRidge: true,
                includeUdf: true,
                udfRevision: .rev201
            ),
            defaultCapacity: DiscCapacityConfig(
                mediaPreset: .dvd5,
                totalSectors: DiscMediaPreset.dvd5.defaultSectors
            ),
            defaultVolumeLabel: "MIXED_DATA"
        ),
        DiscTemplateSpec(
            id: .softwareInstallDisc,
            title: "Software Installation Disc",
            subtitle: "SETUP/ + DOCS/ + REDIST/",
            description: "Structured installer layout with SETUP/, DOCS/, and REDIST/ folders ready for binaries.",
            category: .special,
            defaultFileSystem: FileSystemConfig(
                preset: .iso9660JolietUdf,
                isoLevel: .level2,
                includeJoliet: true,
                includeUdf: true,
                udfRevision: .rev150
            ),
            defaultCapacity: DiscCapacityConfig(
                mediaPreset: .cdR700,
                totalSectors: DiscMediaPreset.cdR700.defaultSectors
            ),
            defaultVolumeLabel: "SOFTWARE_SETUP"
        ),
        DiscTemplateSpec(
            id: .recoveryDisc,
            title: "Recovery Disc",
            subtitle: "BOOT/ + RECOVERY/ + TOOLS/",
            description: "System recovery disc layout with EFI/BIOS boot structure and rescue utilities folders.",
            category: .special,
            defaultFileSystem: FileSystemConfig(
                preset: .iso9660JolietUdf,
                isoLevel: .level2,
                includeJoliet: true,
                includeUdf: true,
                udfRevision: .rev102
            ),
            defaultCapacity: DiscCapacityConfig(
                mediaPreset: .dvd5,
                totalSectors: DiscMediaPreset.dvd5.defaultSectors
            ),
            defaultVolumeLabel: "RECOVERY_DISC"
        ),
        DiscTemplateSpec(
            id: .blurayDataDisc,
            title: "Blu-ray Data Disc",
            subtitle: "UDF 2.50 \u{2022} 25 GB BD-R",
            description: "High-capacity 25 GB Blu-ray data disc using UDF 2.50 Extended File Entries.",
            category: .special,
            defaultFileSystem: FileSystemConfig(
                preset: .udfOnly,
                includeUdf: true,
                udfRevision: .rev250
            ),
            defaultCapacity: DiscCapacityConfig(
                mediaPreset: .bluray25,
                totalSectors: DiscMediaPreset.bluray25.defaultSectors
            ),
            defaultVolumeLabel: "BLURAY_25GB"
        )
    ]

    static func instantiateTemplateRoot(
        templateId: DiscTemplateId,
        volumeLabel: String,
        preserveLegacyAutorun: Bool
    ) throws -> DiscFolder {
        switch templateId {
        case .vcd20:
            return try VcdAuthoringEngine.loadVcdTemplateTree(
                volumeLabel: volumeLabel,
                preserveLegacyAutorunFiles: preserveLegacyAutorun
            )
        case .svcd:
            return folderTree(names: ["SVCD", "MPEG2", "EXT", "SEGMENT"])
        case .audioCd:
            return DiscFolder(id: "root", name: "ROOT", parentId: nil)
        case .audioDataCd:
            return folderTree(names: ["AUDIO_TRACKS", "DATA"])
        case .dvdVideo:
            return folderTree(names: ["VIDEO_TS", "AUDIO_TS"])
        case .bootableDvd, .bootableDataCd, .bootableDataDvd:
            return folderTree(names: ["BOOT"])
        case .softwareInstallDisc:
            return folderTree(names: ["SETUP", "DOCS", "REDIST"])
        case .recoveryDisc:
            return folderTree(names: ["BOOT", "RECOVERY", "TOOLS"])
        case .blankDataCd, .blankCdRom, .blankDvd, .dvdDataDisc, .mixedDataDisc, .blurayDataDisc:
            return DiscFolder(id: "root", name: "ROOT", parentId: nil)
        }
    }

    private static func folderTree(names: [String]) -> DiscFolder {
        return DiscFolder(
            id: "root",
            name: "ROOT",
            parentId: nil,
            children: names.map { name in
                DiscEntry.folder(
                    DiscFolder(
                        id: "dir_\(UUID().uuidString)",
                        name: name,
                        parentId: "root"
                    )
                )
            }
        )
    }
}
