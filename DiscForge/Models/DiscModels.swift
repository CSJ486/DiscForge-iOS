import Foundation

// MARK: - ISO 9660 / UDF

enum Iso9660Level: String, CaseIterable, Identifiable {
    case level1 = "LEVEL_1"
    case level2 = "LEVEL_2"
    case level3 = "LEVEL_3"

    var id: String { rawValue }
    var name: String { rawValue }

    var label: String {
        switch self {
        case .level1: return "Level 1 (8.3 DOS)"
        case .level2: return "Level 2 (31 chars)"
        case .level3: return "Level 3 (>4GB Multi-Extent)"
        }
    }

    var maxNameLength: Int {
        switch self {
        case .level1: return 12
        case .level2: return 31
        case .level3: return 31
        }
    }

    var allowsMultiExtent: Bool {
        switch self {
        case .level1: return false
        case .level2: return false
        case .level3: return true
        }
    }
}

enum UdfRevision: String, CaseIterable, Identifiable {
    case rev102 = "REV_1_02"
    case rev150 = "REV_1_50"
    case rev200 = "REV_2_00"
    case rev201 = "REV_2_01"
    case rev250 = "REV_2_50"
    case rev260 = "REV_2_60"

    var id: String { rawValue }
    var name: String { rawValue }

    var code: Int {
        switch self {
        case .rev102: return 0x0102
        case .rev150: return 0x0150
        case .rev200: return 0x0200
        case .rev201: return 0x0201
        case .rev250: return 0x0250
        case .rev260: return 0x0260
        }
    }

    var label: String {
        switch self {
        case .rev102: return "UDF 1.02"
        case .rev150: return "UDF 1.50"
        case .rev200: return "UDF 2.00"
        case .rev201: return "UDF 2.01"
        case .rev250: return "UDF 2.50"
        case .rev260: return "UDF 2.60"
        }
    }

    var nsrDescriptor: String {
        switch self {
        case .rev102, .rev150: return "NSR02"
        case .rev200, .rev201, .rev250, .rev260: return "NSR03"
        }
    }
}

enum FileSystemPreset: String, CaseIterable, Identifiable, Codable {
    case iso9660 = "ISO_9660"
    case iso9660Joliet = "ISO_9660_JOLIET"
    case udfOnly = "UDF_ONLY"
    case iso9660Udf = "ISO_9660_UDF"
    case iso9660JolietUdf = "ISO_9660_JOLIET_UDF"
    case udfBridge = "UDF_BRIDGE"

    var id: String { rawValue }
    var name: String { rawValue }

    private var spec: (displayName: String, shortCode: String, description: String,
                       iso: Bool, joliet: Bool, udf: Bool, rev: UdfRevision) {
        switch self {
        case .iso9660:
            return ("ISO 9660", "ISO9660",
                    "Standard cross-platform optical filesystem (Level 1/2/3)",
                    true, false, false, .rev102)
        case .iso9660Joliet:
            return ("ISO 9660 + Joliet", "ISO+Joliet",
                    "ISO 9660 with Unicode long filenames up to 64 chars",
                    true, true, false, .rev102)
        case .udfOnly:
            return ("UDF (Universal Disk Format)", "UDF",
                    "Modern optical filesystem supporting large files & Unicode",
                    false, false, true, .rev201)
        case .iso9660Udf:
            return ("ISO 9660 + UDF Bridge", "ISO+UDF",
                    "Interoperable bridge sharing extents between ISO 9660 & UDF",
                    true, false, true, .rev102)
        case .iso9660JolietUdf:
            return ("ISO 9660 + Joliet + UDF", "ISO+Jol+UDF",
                    "Maximum compatibility across legacy BIOS, Windows, macOS & Linux",
                    true, true, true, .rev102)
        case .udfBridge:
            return ("UDF Bridge (DVD Compatible)", "UDF Bridge",
                    "ECMA-167 / OSTA UDF 1.02 + ISO 9660 bridge for DVD players & OSes",
                    true, false, true, .rev102)
        }
    }

    var displayName: String { spec.displayName }
    var shortCode: String { spec.shortCode }
    var description: String { spec.description }
    var hasIso9660: Bool { spec.iso }
    var hasJoliet: Bool { spec.joliet }
    var hasUdf: Bool { spec.udf }
    var defaultUdfRevision: UdfRevision { spec.rev }
}

enum OutputImageFormat: String, CaseIterable, Identifiable {
    case iso = "ISO"
    case binCue = "BIN_CUE"

    var id: String { rawValue }
    var name: String { rawValue }

    var fileExtension: String {
        switch self {
        case .iso: return "iso"
        case .binCue: return "bin"
        }
    }

    var label: String {
        switch self {
        case .iso: return "Standard ISO Image (.iso)"
        case .binCue: return "Raw BIN/CUE Track Image (.bin + .cue)"
        }
    }
}

enum SectorMode: String, CaseIterable, Identifiable {
    case mode1_2048 = "MODE_1_2048"
    case mode2Form1_2048 = "MODE_2_FORM_1_2048"
    case mode2Form2_2324 = "MODE_2_FORM_2_2324"
    case audio2352 = "AUDIO_2352"

    var id: String { rawValue }
    var name: String { rawValue }

    private var spec: (label: String, physical: Int, user: Int, description: String) {
        switch self {
        case .mode1_2048:
            return ("Mode 1 (2048 B)", 2048, 2048, "Standard data CD/DVD/BD sector layout")
        case .mode2Form1_2048:
            return ("Mode 2 Form 1 (2048 B)", 2352, 2048, "CD-ROM XA data sector inside 2352-byte raw frame")
        case .mode2Form2_2324:
            return ("Mode 2 Form 2 (2324 B)", 2352, 2324, "VCD/SVCD MPEG payload sector inside 2352-byte raw frame")
        case .audio2352:
            return ("CD-DA Audio (2352 B)", 2352, 2352, "Raw PCM audio track sector (BIN/CUE only)")
        }
    }

    var label: String { spec.label }
    var physicalSectorBytes: Int { spec.physical }
    var userDataBytes: Int { spec.user }
    var description: String { spec.description }
}

struct FileSystemConfig: Equatable {
    var preset: FileSystemPreset = .iso9660Joliet
    var isoLevel: Iso9660Level = .level2
    var includeJoliet: Bool = true
    var includeRockRidge: Bool = false
    var includeUdf: Bool = false
    var udfRevision: UdfRevision = .rev102
    var outputFormat: OutputImageFormat = .iso
    var sectorMode: SectorMode = .mode1_2048
    var copyProtectionEnabled: Bool = false

    var usesIso9660: Bool { preset.hasIso9660 }
    var usesJoliet: Bool { preset.hasJoliet || (preset.hasIso9660 && includeJoliet) }
    var usesUdf: Bool { preset.hasUdf || includeUdf }

    func summaryLabel() -> String {
        var parts: [String] = []
        if usesIso9660 {
            parts.append("ISO 9660 \(isoLevel.name.replacingOccurrences(of: "_", with: " "))")
        }
        if usesJoliet { parts.append("Joliet") }
        if includeRockRidge && usesIso9660 { parts.append("Rock Ridge") }
        if usesUdf { parts.append(udfRevision.label) }
        if copyProtectionEnabled { parts.append("Copy-Protected") }
        return parts.joined(separator: " + ")
    }
}

// MARK: - Capacity

enum CapacityUnit: String, CaseIterable, Identifiable {
    case bytes = "BYTES"
    case kb = "KB"
    case mb = "MB"
    case gb = "GB"

    var id: String { rawValue }
    var name: String { rawValue }

    var label: String {
        switch self {
        case .bytes: return "Bytes"
        case .kb: return "KB (1024 B)"
        case .mb: return "MB (1024 KB)"
        case .gb: return "GB (1024 MB)"
        }
    }

    var multiplierBytes: Int {
        switch self {
        case .bytes: return 1
        case .kb: return 1024
        case .mb: return 1024 * 1024
        case .gb: return 1024 * 1024 * 1024
        }
    }
}

enum DiscMediaPreset: String, CaseIterable, Identifiable, Codable {
    case cdRom650 = "CD_ROM_650"
    case cdR700 = "CD_R_700"
    case miniCd = "MINI_CD"
    case customCd = "CUSTOM_CD"
    case dvd5 = "DVD_5"
    case dvd9 = "DVD_9"
    case miniDvd = "MINI_DVD"
    case customDvd = "CUSTOM_DVD"
    case bluray25 = "BLURAY_25"
    case customBluray = "CUSTOM_BLURAY"
    case custom = "CUSTOM"

    var id: String { rawValue }
    var name: String { rawValue }

    private var spec: (displayName: String, category: String, sectors: Int, configurable: Bool) {
        switch self {
        case .cdRom650: return ("CD-ROM 650 MB", "CD", 333_000, false)
        case .cdR700: return ("CD-R 700 MB", "CD", 360_000, false)
        case .miniCd: return ("Mini CD (185 MB)", "CD", 94_500, true)
        case .customCd: return ("Custom CD Size", "CD", 360_000, true)
        case .dvd5: return ("DVD-5 Single Layer (4.7 GB)", "DVD", 2_295_104, false)
        case .dvd9: return ("DVD-9 Dual Layer (8.5 GB)", "DVD", 4_173_824, false)
        case .miniDvd: return ("Mini DVD (1.46 GB)", "DVD", 714_544, true)
        case .customDvd: return ("Custom DVD Size", "DVD", 2_295_104, true)
        case .bluray25: return ("Blu-ray BD-R (25 GB)", "BD", 12_219_392, false)
        case .customBluray: return ("Custom Blu-ray Size", "BD", 12_219_392, true)
        case .custom: return ("Custom Capacity", "Custom", 360_000, true)
        }
    }

    var displayName: String { spec.displayName }
    var category: String { spec.category }
    var defaultSectors: Int { spec.sectors }
    var defaultSectorMode: SectorMode { .mode1_2048 }
    var isConfigurable: Bool { spec.configurable }
}

struct DiscCapacityConfig: Equatable {
    var mediaPreset: DiscMediaPreset
    var totalSectors: Int
    var sectorMode: SectorMode
    var fullCapacityPadding: Bool

    init(
        mediaPreset: DiscMediaPreset = .cdR700,
        totalSectors: Int? = nil,
        sectorMode: SectorMode? = nil,
        fullCapacityPadding: Bool = false
    ) {
        self.mediaPreset = mediaPreset
        self.totalSectors = totalSectors ?? mediaPreset.defaultSectors
        self.sectorMode = sectorMode ?? mediaPreset.defaultSectorMode
        self.fullCapacityPadding = fullCapacityPadding
    }

    var totalUserCapacityBytes: Int { totalSectors * sectorMode.userDataBytes }
    var totalPhysicalCapacityBytes: Int { totalSectors * sectorMode.physicalSectorBytes }
}

struct DiscCapacityStats: Equatable {
    var totalCapacityBytes: Int
    var usedDataBytes: Int
    var metadataOverheadBytes: Int
    var estimatedImageBytes: Int
    var availableCapacityBytes: Int
    var fileCount: Int
    var folderCount: Int
    var totalSectorsRequired: Int
    var discTotalSectors: Int
    var percentConsumed: Float
    var exceedsCapacity: Bool
}

struct DiscCompressionEstimate: Equatable {
    var originalBytes: Int
    var estimatedCompressedBytes: Int
    var compressionRatioPercent: Double
    var spaceSavingsPercent: Double
    var compressibleBytes: Int
    var incompressibleBytes: Int
    var dominantContentNote: String
    var isManualOverride: Bool = false
    var manualRatioPercent: Int? = nil
}

struct DiscMetadata: Equatable {
    var volumeLabel: String = "DISCFORGE_DISC"
    var systemId: String = "IOS_DISCFORGE"
    var publisherId: String = ""
    var applicationId: String = "DISCFORGE_AUTHORING_ENGINE"
    var creationTimestampMillis: Int = nowMillis()
}

// MARK: - Boot

enum BootEmulationType: String, CaseIterable, Identifiable {
    case noEmulation = "NO_EMULATION"
    case floppy120 = "FLOPPY_1_20"
    case floppy144 = "FLOPPY_1_44"
    case floppy288 = "FLOPPY_2_88"
    case hardDisk = "HARD_DISK"

    var id: String { rawValue }
    var name: String { rawValue }

    var code: Int {
        switch self {
        case .noEmulation: return 0x00
        case .floppy120: return 0x01
        case .floppy144: return 0x02
        case .floppy288: return 0x03
        case .hardDisk: return 0x04
        }
    }

    var label: String {
        switch self {
        case .noEmulation: return "No Emulation"
        case .floppy120: return "1.2 MB Floppy"
        case .floppy144: return "1.44 MB Floppy"
        case .floppy288: return "2.88 MB Floppy"
        case .hardDisk: return "Hard Disk Emulation"
        }
    }

    var fixedSectors: Int? {
        switch self {
        case .noEmulation: return nil
        case .floppy120, .floppy144, .floppy288, .hardDisk: return 1
        }
    }
}

enum BootPlatform: String, CaseIterable, Identifiable {
    case x86Bios = "X86_BIOS"
    case efi = "EFI"

    var id: String { rawValue }
    var name: String { rawValue }

    var code: Int {
        switch self {
        case .x86Bios: return 0x00
        case .efi: return 0xEF
        }
    }

    var label: String {
        switch self {
        case .x86Bios: return "80x86 / Legacy BIOS"
        case .efi: return "UEFI / EFI"
        }
    }
}

// MARK: - Content sources and tree

/// Where the bytes of a file on the disc come from.
/// `externalFile` replaces Android's SAF content URI: it is a file URL handed out by the
/// iOS document picker (security scoped) and is opened through `ScopedAccessRegistry`.
enum FileContentSource: Equatable {
    case externalFile(url: URL, sizeBytes: Int, displayName: String)
    case localFile(path: String, sizeBytes: Int)
    case assetZipEntry(zipAssetPath: String, entryPath: String, sizeBytes: Int)
    case isoExtentSlice(url: URL, extentLba: Int, sizeBytes: Int, displayName: String)
    case localIsoExtentSlice(filePath: String, extentLba: Int, sizeBytes: Int)
    case inMemoryBytes(bytes: [UInt8])

    var sizeBytes: Int {
        switch self {
        case .externalFile(_, let sizeBytes, _): return sizeBytes
        case .localFile(_, let sizeBytes): return sizeBytes
        case .assetZipEntry(_, _, let sizeBytes): return sizeBytes
        case .isoExtentSlice(_, _, let sizeBytes, _): return sizeBytes
        case .localIsoExtentSlice(_, _, let sizeBytes): return sizeBytes
        case .inMemoryBytes(let bytes): return bytes.count
        }
    }
}

struct BootConfig: Equatable {
    var enabled: Bool = false
    var bootImageName: String = ""
    var bootImageSource: FileContentSource? = nil
    var bootImageSize: Int = 0
    var emulationType: BootEmulationType = .noEmulation
    var platform: BootPlatform = .x86Bios
    var loadSegment: Int = 0x07C0
    var sectorsToLoad: Int = 4
    var patchBootInfoTable: Bool = false
    var secondaryEfiSource: FileContentSource? = nil
    var secondaryEfiName: String = ""
    var secondaryEfiSize: Int = 0
}

struct DiscFolder: Identifiable, Equatable {
    var id: String
    var name: String
    var parentId: String?
    var modifiedAtMillis: Int
    var children: [DiscEntry]

    init(
        id: String,
        name: String,
        parentId: String?,
        modifiedAtMillis: Int = nowMillis(),
        children: [DiscEntry] = []
    ) {
        self.id = id
        self.name = name
        self.parentId = parentId
        self.modifiedAtMillis = modifiedAtMillis
        self.children = children
    }
}

struct DiscFile: Identifiable, Equatable {
    var id: String
    var name: String
    var parentId: String?
    var modifiedAtMillis: Int
    var source: FileContentSource
    /// Upper-case extension without the dot ("" when there is none). Kotlin name: `extension`.
    var fileExtension: String
    var isTemplateLegacyFile: Bool

    init(
        id: String,
        name: String,
        parentId: String?,
        modifiedAtMillis: Int = nowMillis(),
        source: FileContentSource,
        fileExtension: String? = nil,
        isTemplateLegacyFile: Bool = false
    ) {
        self.id = id
        self.name = name
        self.parentId = parentId
        self.modifiedAtMillis = modifiedAtMillis
        self.source = source
        self.fileExtension = fileExtension ?? name.substringAfterLast(".", missingDelimiterValue: "").uppercased()
        self.isTemplateLegacyFile = isTemplateLegacyFile
    }
}

/// Kotlin `sealed interface DiscEntry` with `DiscFolder` / `DiscFile`.
enum DiscEntry: Identifiable, Equatable {
    case folder(DiscFolder)
    case file(DiscFile)

    var id: String {
        switch self {
        case .folder(let f): return f.id
        case .file(let f): return f.id
        }
    }

    var name: String {
        switch self {
        case .folder(let f): return f.name
        case .file(let f): return f.name
        }
    }

    var parentId: String? {
        switch self {
        case .folder(let f): return f.parentId
        case .file(let f): return f.parentId
        }
    }

    var modifiedAtMillis: Int {
        switch self {
        case .folder(let f): return f.modifiedAtMillis
        case .file(let f): return f.modifiedAtMillis
        }
    }

    var asFolder: DiscFolder? {
        if case .folder(let f) = self { return f }
        return nil
    }

    var asFile: DiscFile? {
        if case .file(let f) = self { return f }
        return nil
    }

    var isFolder: Bool {
        if case .folder = self { return true }
        return false
    }

    /// Returns a copy with a different name (Kotlin `copy(name = ...)`).
    func renamed(_ newName: String) -> DiscEntry {
        switch self {
        case .folder(var f):
            f.name = newName
            return .folder(f)
        case .file(var f):
            f.name = newName
            return .file(f)
        }
    }

    /// Returns a copy with a different parent id (Kotlin `copy(parentId = ...)`).
    func withParentId(_ newParentId: String?) -> DiscEntry {
        switch self {
        case .folder(var f):
            f.parentId = newParentId
            return .folder(f)
        case .file(var f):
            f.parentId = newParentId
            return .file(f)
        }
    }
}

enum DiscSortField: String, CaseIterable, Identifiable {
    case name = "NAME"
    case size = "SIZE"
    case type = "TYPE"

    var id: String { rawValue }
}

enum ValidationSeverity: String, CaseIterable {
    case info = "INFO"
    case warning = "WARNING"
    case error = "ERROR"
}

struct FilenameValidationIssue: Equatable, Identifiable {
    var entryId: String
    var originalName: String
    var suggestedName: String
    var reason: String
    var severity: ValidationSeverity

    var id: String { "\(entryId)|\(reason)" }
}

// MARK: - Templates

enum DiscTemplateCategory: String, CaseIterable, Identifiable {
    case cd = "CD"
    case dvd = "DVD"
    case special = "SPECIAL"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .cd: return "CD Templates"
        case .dvd: return "DVD Templates"
        case .special: return "Boot & High-Capacity"
        }
    }
}

enum DiscTemplateId: String, CaseIterable, Identifiable {
    case blankDataCd = "BLANK_DATA_CD"
    case blankCdRom = "BLANK_CD_ROM"
    case vcd20 = "VCD_2_0"
    case svcd = "SVCD"
    case audioCd = "AUDIO_CD"
    case audioDataCd = "AUDIO_DATA_CD"
    case blankDvd = "BLANK_DVD"
    case dvdDataDisc = "DVD_DATA_DISC"
    case dvdVideo = "DVD_VIDEO"
    case bootableDvd = "BOOTABLE_DVD"
    case bootableDataCd = "BOOTABLE_DATA_CD"
    case bootableDataDvd = "BOOTABLE_DATA_DVD"
    case mixedDataDisc = "MIXED_DATA_DISC"
    case softwareInstallDisc = "SOFTWARE_INSTALL_DISC"
    case recoveryDisc = "RECOVERY_DISC"
    case blurayDataDisc = "BLURAY_DATA_DISC"

    var id: String { rawValue }
    var name: String { rawValue }
}

struct DiscTemplateSpec: Identifiable, Equatable {
    var id: DiscTemplateId
    var title: String
    var subtitle: String
    var description: String
    var category: DiscTemplateCategory
    var defaultFileSystem: FileSystemConfig
    var defaultCapacity: DiscCapacityConfig
    var defaultVolumeLabel: String
    var complianceNote: String? = nil
    var supportsLegacyAutorunToggle: Bool = false
}

// MARK: - Progress and inspection results

struct ImageCreationProgress: Equatable {
    var currentOperation: String
    var bytesWritten: Int
    var totalBytes: Int
    var currentFilename: String
    var sectorsWritten: Int
    var totalSectors: Int
    var isCompleted: Bool = false
    var isCancelled: Bool = false
    var errorMessage: String? = nil

    var percentage: Float {
        if totalBytes <= 0 { return 0 }
        let value = Float(bytesWritten) / Float(totalBytes)
        return min(max(value, 0), 1)
    }
}

struct InspectedDiscEntry: Equatable, Identifiable {
    var path: String
    var name: String
    var isDirectory: Bool
    var sizeBytes: Int
    var extentLba: Int
    var modifiedTimestamp: String
    var inlineData: [UInt8]? = nil

    var id: String { path }
}

struct IntegrityCheckResult: Equatable {
    var isValid: Bool
    var summary: String
    var checks: [String]
    var warnings: [String]
}

struct InspectedBootEntry: Equatable {
    var platform: BootPlatform
    var emulationType: BootEmulationType
    var bootable: Bool
    var loadSegment: Int
    var systemType: Int
    var sectorCount: Int
    var bootImageLba: Int
    var estimatedSizeBytes: Int
    var hasBootInfoTable: Bool = false
}

struct ImageInspectionResult: Equatable {
    var filename: String
    var uriString: String
    var imageFormat: String
    var filesystemSummary: String
    var iso9660Level: String?
    var hasJoliet: Bool
    var hasRockRidge: Bool
    var udfRevision: String?
    var volumeLabel: String
    var systemId: String
    var publisherId: String
    var applicationId: String
    var totalImageBytes: Int
    var sectorCount: Int
    var sectorSize: Int
    var fileCount: Int
    var directoryCount: Int
    var creationTimestamp: String
    var discCapacityProfile: String
    var isBootable: Bool
    var bootDetails: String?
    var bootEntries: [InspectedBootEntry] = []
    var entries: [InspectedDiscEntry]
    var integrity: IntegrityCheckResult
    var isAudioCd: Bool = false
    var audioTracks: [InspectedAudioTrack] = []
    var cueSheetSource: String? = nil
    var hasCopyProtection: Bool = false
    var copyProtectionScheme: String? = nil
    var copyProtectionDetails: String? = nil
    var cueFileTracks: [InspectedCueFileTrack] = []
}

enum DiscAuthoringMode: String, CaseIterable, Identifiable {
    case standardData = "STANDARD_DATA"
    case audioCdStandard = "AUDIO_CD_STANDARD"
    case audioCdEnhanced = "AUDIO_CD_ENHANCED"
    case mixedAudioData = "MIXED_AUDIO_DATA"

    var id: String { rawValue }
    var name: String { rawValue }
}

struct ImageChecksumResult: Equatable {
    var md5: String
    var sha1: String
    var sha256: String
    var byteCount: Int
}

// MARK: - Audio CD

enum CueSubcodeFlag: String, CaseIterable, Identifiable, Hashable {
    case dcp = "DCP"
    case fourCh = "FOUR_CH"
    case pre = "PRE"
    case scms = "SCMS"

    var id: String { rawValue }

    /// Text used inside a CUE sheet `FLAGS` line.
    var code: String {
        switch self {
        case .dcp: return "DCP"
        case .fourCh: return "4CH"
        case .pre: return "PRE"
        case .scms: return "SCMS"
        }
    }

    var label: String {
        switch self {
        case .dcp: return "DCP (Digital Copy Permitted)"
        case .fourCh: return "4CH (Quad / 4-Channel Audio)"
        case .pre: return "PRE (50/15\u{00B5}s Pre-Emphasis)"
        case .scms: return "SCMS (Serial Copy Management)"
        }
    }
}

struct AudioCdDiscMetadata: Equatable {
    var albumTitle: String = ""
    var albumPerformer: String = ""
    var songwriter: String = ""
    var composer: String = ""
    var arranger: String = ""
    var genre: String = "Audio CD"
    var date: String = ""
    var catalogMcn: String = ""
    var discId: String = ""
    var comment: String = "Authored with DiscForge Audio CD Engine (16-bit 44.1 kHz PCM)"
    var message: String = ""
    var isEnhancedCdExtra: Bool = false
}

struct AudioTrackMetadata: Equatable {
    var title: String = ""
    var performer: String = ""
    var songwriter: String = ""
    var isrc: String = ""
    var flags: Set<CueSubcodeFlag> = []
    var pregapMsf: String = ""
    var postgapMsf: String = ""
    var index00PauseFrames: Int = 0
}

enum AudioRipFormat: String, CaseIterable, Identifiable {
    case wav = "WAV"
    case flac = "FLAC"

    var id: String { rawValue }
    var name: String { rawValue }

    var fileExtension: String {
        switch self {
        case .wav: return "wav"
        case .flac: return "flac"
        }
    }

    var mimeType: String {
        switch self {
        case .wav: return "audio/wav"
        case .flac: return "audio/flac"
        }
    }

    var label: String {
        switch self {
        case .wav: return "WAV (16-bit 44.1 kHz PCM)"
        case .flac: return "FLAC (Lossless 16-bit)"
        }
    }
}

struct InspectedAudioTrack: Equatable, Identifiable {
    var trackNumber: Int
    var title: String
    var performer: String = ""
    var isrc: String = ""
    var flags: Set<CueSubcodeFlag> = []
    var startSector: Int
    var sectorCount: Int
    var durationMsf: String
    var binUriString: String
    var binFilename: String = ""
    var fileIndex: Int = 0

    var id: Int { trackNumber }
}

struct InspectedCueFileTrack: Equatable, Identifiable {
    var trackNumber: Int
    var trackMode: String
    var isAudio: Bool
    var fileIndex: Int
    var binFilename: String
    var title: String = ""
    var binUriString: String = ""
    var fileByteSize: Int = 0
    var startSectorInFile: Int = 0
    var sectorCount: Int = 0
    var durationMsf: String = "--:--:--"
    var isAttached: Bool = false

    var id: Int { trackNumber }
}

struct AudioPreviewState: Equatable {
    var trackNumber: Int
    var trackTitle: String
    var currentMsf: String = "00:00:00"
    var totalMsf: String = "00:00:00"
    var progress: Double = 0
    var isPlaying: Bool = true
}

// MARK: - Floppy and converters

enum FloppyPreset: String, CaseIterable, Identifiable {
    case floppy360K = "FLOPPY_360K"
    case floppy720K = "FLOPPY_720K"
    case floppy120M = "FLOPPY_1_20M"
    case floppy144M = "FLOPPY_1_44M"
    case floppy168MDmf = "FLOPPY_1_68M_DMF"
    case floppy288M = "FLOPPY_2_88M"
    case custom = "CUSTOM"

    var id: String { rawValue }
    var name: String { rawValue }

    private var spec: (label: String, tracks: Int, heads: Int, spt: Int, media: Int,
                       spc: Int, rootEntries: Int, spf: Int, boot: BootEmulationType?) {
        switch self {
        case .floppy360K: return ("360 KB (5.25\" DS/DD)", 40, 2, 9, 0xFD, 2, 112, 2, nil)
        case .floppy720K: return ("720 KB (3.5\" DS/DD)", 80, 2, 9, 0xF9, 2, 112, 3, nil)
        case .floppy120M: return ("1.2 MB (5.25\" DS/HD)", 80, 2, 15, 0xF9, 1, 224, 7, .floppy120)
        case .floppy144M: return ("1.44 MB (3.5\" DS/HD)", 80, 2, 18, 0xF0, 1, 224, 9, .floppy144)
        case .floppy168MDmf: return ("1.68 MB DMF (3.5\" MS)", 80, 2, 21, 0xF0, 2, 224, 5, nil)
        case .floppy288M: return ("2.88 MB (3.5\" DS/ED)", 80, 2, 36, 0xF0, 2, 240, 9, .floppy288)
        case .custom: return ("Custom CHS Floppy", 80, 2, 18, 0xF0, 1, 224, 9, .floppy144)
        }
    }

    var label: String { spec.label }
    var tracks: Int { spec.tracks }
    var heads: Int { spec.heads }
    var sectorsPerTrack: Int { spec.spt }
    var mediaByte: Int { spec.media }
    var sectorsPerCluster: Int { spec.spc }
    var rootDirEntries: Int { spec.rootEntries }
    var sectorsPerFat: Int { spec.spf }
    var bootEmulation: BootEmulationType? { spec.boot }

    var totalSectors: Int { tracks * heads * sectorsPerTrack }
    var totalBytes: Int { totalSectors * 512 }
}

enum DiscConvertFormat: String, CaseIterable, Identifiable {
    case iso = "ISO"
    case binCue = "BIN_CUE"
    case ccdImg = "CCD_IMG"
    case chd = "CHD"
    case mdfMds = "MDF_MDS"
    case imgRaw = "IMG_RAW"

    var id: String { rawValue }
    var name: String { rawValue }

    var fileExtension: String {
        switch self {
        case .iso: return "iso"
        case .binCue: return "bin"
        case .ccdImg: return "img"
        case .chd: return "chd"
        case .mdfMds: return "mdf"
        case .imgRaw: return "img"
        }
    }

    var sidecarExtension: String? {
        switch self {
        case .binCue: return "cue"
        case .ccdImg: return "ccd"
        case .mdfMds: return "mds"
        default: return nil
        }
    }

    var label: String {
        switch self {
        case .iso: return "ISO (.iso)"
        case .binCue: return "BIN / CUE (.bin + .cue)"
        case .ccdImg: return "CCD / IMG (.img + .ccd)"
        case .chd: return "MAME CHD (.chd)"
        case .mdfMds: return "MDF / MDS (.mdf + .mds)"
        case .imgRaw: return "Raw Optical IMG (.img)"
        }
    }

    var description: String {
        switch self {
        case .iso: return "Standard 2048 B/sector optical disc image"
        case .binCue: return "Raw 2352 B/sector image with CUE track sheet"
        case .ccdImg: return "CloneCD raw optical image + .ccd TOC & track descriptor"
        case .chd: return "Compressed Hunks of Data optical archive with track metadata"
        case .mdfMds: return "Alcohol 120% raw 2352 B image + Media Descriptor sidecar"
        case .imgRaw: return "Unpacked 2048 B/sector raw optical image"
        }
    }
}

enum ChdOutputMode: String, CaseIterable, Identifiable {
    case v4Zlib = "V4_ZLIB"
    case v5Uncompressed = "V5_UNCOMPRESSED"

    var id: String { rawValue }
    var name: String { rawValue }

    var label: String {
        switch self {
        case .v4Zlib: return "CHD v4 (Zlib Compressed)"
        case .v5Uncompressed: return "CHD v5 (Uncompressed 4B Map)"
        }
    }

    var shortLabel: String {
        switch self {
        case .v4Zlib: return "v4 Zlib"
        case .v5Uncompressed: return "v5 Uncompressed"
        }
    }
}

enum ConverterSectorOverride: String, CaseIterable, Identifiable {
    case auto = "AUTO"
    case mode1 = "MODE_1"
    case mode2Xa = "MODE_2_XA"

    var id: String { rawValue }
    var name: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "Auto (Detect from Source)"
        case .mode1: return "Force Mode 1 (2048 B Data)"
        case .mode2Xa: return "Force Mode 2 / XA (CD-ROM XA)"
        }
    }
}

struct DiscTrackDescriptor: Equatable, Identifiable {
    var trackNumber: Int
    /// "MODE1", "MODE1_RAW", "MODE2_RAW", "AUDIO"
    var modeLabel: String
    var sectorSize: Int = 2352
    var startLba: Int = 0
    var frameCount: Int = 0
    var pregapFrames: Int = 0
    var controlFlags: Int = 0x14
    var isAudio: Bool = false
    var isMode2: Bool = false

    var id: Int { trackNumber }
}

struct ParsedCueOrCcdSheet: Equatable {
    /// "CloneCD (.ccd)" or "CUE Sheet (.cue)"
    var formatLabel: String
    var version: String = "3"
    var sessions: Int = 1
    var tocEntries: Int = 0
    var dataTracksScrambled: Bool = false
    var referencedImageFilename: String? = nil
    var tracks: [DiscTrackDescriptor] = []
    var rawText: String = ""
}

struct ChdImageHeaderInfo: Equatable {
    var version: Int
    var compressionLabel: String
    var isReadableCodec: Bool
    var logicalBytes: Int
    var hunkBytes: Int
    var unitBytes: Int
    var totalHunks: Int
    var totalFrames: Int
    var rawSha1Hex: String
    var sha1Hex: String
    var tracks: [DiscTrackDescriptor] = []
    var metadataTags: [String] = []
    var unsupportedCodecReason: String? = nil
}

struct DiscConversionOptions: Equatable {
    var sectorOverride: ConverterSectorOverride = .auto
    var chdOutputMode: ChdOutputMode = .v4Zlib
    var chdZlibLevel: Int = 6
    var ccdInclude2448Subchannel: Bool = false
    var verifyChecksums: Bool = true
}

struct DiscConversionReport: Equatable {
    var sourceFilename: String
    var targetFormat: DiscConvertFormat
    var primaryOutputFilename: String
    var sidecarOutputFilename: String?
    var inputBytes: Int
    var outputBytes: Int
    var sidecarBytes: Int
    var sectorCount: Int
    var outputSectorSize: Int
    var sha1Hex: String?
    var crc32Hex: String?
    var elapsedMs: Int
    var generatedSidecarPreview: String? = nil
    var compressionSavedPercent: Double? = nil
}

// MARK: - Persistence and conflicts

struct RecentProjectRecord: Codable, Equatable, Identifiable {
    var id: String
    var projectName: String
    var volumeLabel: String
    var filesystemSummary: String
    var mediaPresetName: String
    var templateName: String?
    var fileCount: Int
    var usedBytes: Int
    var updatedAtMillis: Int
    var lastOutputUri: String? = nil
}

enum FileConflictAction: String {
    case overwrite = "OVERWRITE"
    case copy = "COPY"
    case cancel = "CANCEL"
}

struct FileConflictPrompt: Equatable, Identifiable {
    var id: String
    var filename: String
    var targetLocation: String
    var detailMessage: String
    var remainingConflictCount: Int = 0
}

struct FileConflictDecision: Equatable {
    var action: FileConflictAction
    var applyToAll: Bool = false
}

struct ExplorerTaskProgress: Equatable {
    var title: String
    var detail: String
    var percent: Int = 0
    var completedItems: Int = 0
    var totalItems: Int = 0
    var bytesProcessed: Int = 0
    var totalBytes: Int = 0
    var isRunning: Bool = true
    var isCompleted: Bool = false
    var isError: Bool = false

    var fraction: Double {
        Double(min(max(percent, 0), 100)) / 100.0
    }
}

enum OpticalDiscType: String, CaseIterable, Identifiable {
    case cdR = "CD_R"
    case cdRom = "CD_ROM"
    case audioCd = "AUDIO_CD"
    case dvd = "DVD"
    case dvdDl = "DVD_DL"
    case bluray = "BLURAY"
    case custom = "CUSTOM"

    var id: String { rawValue }
    var name: String { rawValue }

    var label: String {
        switch self {
        case .cdR: return "CD-R / CD-RW (700 MB)"
        case .cdRom: return "CD-ROM (650 MB)"
        case .audioCd: return "Audio CD-DA (80 min)"
        case .dvd: return "DVD (DVD-R / DVD+R / DVD-RW)"
        case .dvdDl: return "DVD-9 Dual Layer (8.5 GB)"
        case .bluray: return "Blu-ray (BD-R / BD-RE)"
        case .custom: return "Custom Optical Disc"
        }
    }

    var shortCode: String {
        switch self {
        case .cdR: return "CD-R/RW"
        case .cdRom: return "CD-ROM"
        case .audioCd: return "Audio CD"
        case .dvd: return "DVD"
        case .dvdDl: return "DVD-9 DL"
        case .bluray: return "Blu-ray"
        case .custom: return "Custom"
        }
    }

    var standardPreset: DiscMediaPreset {
        switch self {
        case .cdR: return .cdR700
        case .cdRom: return .cdRom650
        case .audioCd: return .cdR700
        case .dvd: return .dvd5
        case .dvdDl: return .dvd9
        case .bluray: return .bluray25
        case .custom: return .custom
        }
    }
}

struct LoadedDiscDetailsSummary: Equatable {
    var discType: OpticalDiscType
    var discTypeDisplay: String
    var standardCapacityBytes: Int
    var totalSectorsCapacity: Int
    var usedSpaceBytes: Int
    var payloadContentBytes: Int
    var remainingFreeBytes: Int
    var percentUsed: Double
    var exceedsStandardCapacity: Bool
    var isFullCapacityDump: Bool
    var volumeLabel: String
    var filesystemSummary: String
    var sectorSize: Int
    var imageFormat: String
}
