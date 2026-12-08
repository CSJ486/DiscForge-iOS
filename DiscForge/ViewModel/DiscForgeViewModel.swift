import Foundation
import Observation

/// Where finished images and exported files go when the user has not picked a folder.
enum OutputLocation {
    /// `Documents/DiscForge` (visible in the Files app under "On My iPhone / DiscForge").
    static func defaultFolder() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let folder = docs.appendingPathComponent("DiscForge", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Resolves a user-picked folder (security scoped) or falls back to the default folder.
    static func resolve(_ picked: URL?) -> URL {
        guard let picked = picked else { return defaultFolder() }
        ScopedAccessRegistry.shared.retain(picked)
        return picked
    }
}

/// Central app state and actions (Kotlin `DiscForgeViewModel`).
///
/// The class is split over several files:
/// - `DiscForgeViewModel.swift`: project editing, boot images, folder tree, building images
/// - `DiscForgeViewModel+Explorer.swift`: image explorer, extraction, audio ripping
/// - `DiscForgeViewModel+Tools.swift`: floppy creator, converter and DiscUtils tools
@MainActor
@Observable
final class DiscForgeViewModel {

    // MARK: Observable state

    var projectState = DiscProjectUiState()
    var settings: AppSettings
    var recentProjects: [RecentProjectRecord]

    var buildProgress: ImageCreationProgress? = nil
    var isBuildDialogMinimized = false

    var inspectedImage: ImageInspectionResult? = nil
    var explorerStatus: String? = nil
    var isInspecting = false
    var extractionProgress: String? = nil
    var checksumResult: ImageChecksumResult? = nil
    var isComputingChecksums = false
    var processingMessage: String? = nil
    var fileConflictPrompt: FileConflictPrompt? = nil

    // Floppy creator
    var floppyFiles: [FloppyInputFile] = []
    var floppyStatus: String? = nil

    // CDs converter
    var converterSourceFilename: String? = nil
    var converterSourceBytes: Int = 0
    var converterDetectedLayout: DetectedOpticalImageLayout? = nil
    var converterProgress: Float = 0
    var converterIsConverting = false
    var converterStatus: String? = nil

    // DiscUtils
    var discUtilsAnalysis: DiscUtilsAnalysis? = nil
    var discUtilsSectorLba: Int = 0
    var discUtilsSectorHex: String = ""
    var discUtilsStatus: String? = nil

    // MARK: Internal (not observed)

    @ObservationIgnored let storageRepo = ProjectStorageRepository()
    @ObservationIgnored let streamResolver: ContentStreamResolver
    @ObservationIgnored let imageReader = IsoImageReader()
    @ObservationIgnored let writerEngine: DiscImageWriterEngine

    @ObservationIgnored var activeBuildTask: Task<Void, Never>? = nil
    @ObservationIgnored var activeBackgroundTaskTitles: [String: String] = [:]
    @ObservationIgnored var lastOsProgressUpdateMs: Int = 0
    @ObservationIgnored var lastOsProgressPercent: Int = -1

    @ObservationIgnored var activeConflictContinuation: CheckedContinuation<FileConflictDecision, Never>? = nil

    // Explorer CUE / BIN state
    @ObservationIgnored var pendingCueText: String? = nil
    @ObservationIgnored var pendingCueFilename: String? = nil
    @ObservationIgnored var activeSectorSource: RandomAccessSectorSource? = nil

    // Tool sources
    @ObservationIgnored var converterSourceURL: URL? = nil
    @ObservationIgnored var discUtilsSourceURL: URL? = nil

    init() {
        let repo = ProjectStorageRepository()
        let resolver = ContentStreamResolver()
        self.streamResolver = resolver
        self.writerEngine = DiscImageWriterEngine(streamResolver: resolver)
        self.settings = repo.loadSettings()
        self.recentProjects = repo.loadRecentProjects()
    }

    // MARK: - Conflict prompts

    func requestConflictDecision(
        filename: String,
        targetLocation: String,
        detailMessage: String,
        remainingConflictCount: Int = 0
    ) async -> FileConflictDecision {
        // Serialise prompts: wait until a previous prompt was answered.
        while activeConflictContinuation != nil {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return await withCheckedContinuation { (continuation: CheckedContinuation<FileConflictDecision, Never>) in
            self.activeConflictContinuation = continuation
            self.fileConflictPrompt = FileConflictPrompt(
                id: UUID().uuidString,
                filename: filename,
                targetLocation: targetLocation,
                detailMessage: detailMessage,
                remainingConflictCount: remainingConflictCount
            )
        }
    }

    func resolveFileConflict(action: FileConflictAction, applyToAll: Bool = false) {
        let continuation = activeConflictContinuation
        activeConflictContinuation = nil
        fileConflictPrompt = nil
        continuation?.resume(returning: FileConflictDecision(action: action, applyToAll: applyToAll))
    }

    // MARK: - Project creation

    func createNewBlankProject() {
        let preset = settings.defaultFileSystemPreset
        let media = settings.defaultMediaPreset
        projectState = DiscProjectUiState(
            projectName: "New Disc Project",
            fsConfig: FileSystemConfig(
                preset: preset,
                includeJoliet: preset.hasJoliet,
                includeUdf: preset.hasUdf,
                udfRevision: preset.defaultUdfRevision
            ),
            capacityConfig: DiscCapacityConfig(
                mediaPreset: media,
                totalSectors: media.defaultSectors,
                sectorMode: media.defaultSectorMode
            ),
            preserveLegacyVcdFiles: settings.preserveLegacyVcdFiles,
            statusBanner: "Created blank disc project"
        )
    }

    func applyTemplate(_ template: DiscTemplateSpec) {
        let preserveLegacy = projectState.preserveLegacyVcdFiles
        let root: DiscFolder
        do {
            root = try TemplateRepository.instantiateTemplateRoot(
                templateId: template.id,
                volumeLabel: template.defaultVolumeLabel,
                preserveLegacyAutorun: preserveLegacy
            )
        } catch {
            projectState.statusBanner = "Failed to load template: \(error.friendlyMessage)"
            return
        }
        let isAudio = template.id == .audioCd
        let defaultAudioMeta = isAudio
            ? AudioCdDiscMetadata(albumTitle: "My Audio Album", albumPerformer: "Artist")
            : AudioCdDiscMetadata()
        let effectiveProjectName = isAudio ? "My Audio Album" : template.title
        let initialCue = DiscProjectUiState.buildDefaultCue(
            root: root,
            fsConfig: template.defaultFileSystem,
            capacityConfig: template.defaultCapacity,
            volumeLabel: template.defaultVolumeLabel,
            publisherId: projectState.metadata.publisherId,
            audioCdMeta: defaultAudioMeta,
            trackMetaMap: [:],
            projectName: effectiveProjectName
        )

        var next = projectState
        next.projectId = UUID().uuidString
        next.projectName = effectiveProjectName
        next.activeTemplate = template
        next.rootFolder = root
        next.currentFolderId = "root"
        next.fsConfig = template.defaultFileSystem
        next.capacityConfig = template.defaultCapacity
        next.metadata.volumeLabel = template.defaultVolumeLabel
        next.audioCdMetadata = defaultAudioMeta
        next.trackMetadataMap = [:]
        let bootTemplates: Set<DiscTemplateId> = [.bootableDvd, .bootableDataCd, .bootableDataDvd]
        if bootTemplates.contains(template.id) {
            var boot = projectState.bootConfig
            boot.enabled = true
            next.bootConfig = boot
        } else {
            next.bootConfig = BootConfig()
        }
        next.cueSheetText = initialCue
        next.cueManuallyEdited = false
        next.statusBanner = "Loaded template: \(template.title)"
        projectState = next
    }

    func togglePreserveLegacyVcdFiles(_ preserve: Bool) {
        var state = projectState
        if state.activeTemplate?.id == .vcd20 {
            if let updatedRoot = try? VcdAuthoringEngine.loadVcdTemplateTree(
                volumeLabel: state.metadata.volumeLabel,
                preserveLegacyAutorunFiles: preserve
            ) {
                state.rootFolder = updatedRoot
            }
        }
        state.preserveLegacyVcdFiles = preserve
        projectState = state
    }

    // MARK: - Project metadata editing

    func updateProjectName(_ name: String) {
        var next = projectState
        next.projectName = name
        projectState = next.withSyncedCue(next.rootFolder)
    }

    func updateMetadata(_ transform: (DiscMetadata) -> DiscMetadata) {
        let state = projectState
        let updatedMeta = transform(state.metadata)
        var updatedRoot = state.rootFolder
        if state.activeTemplate?.id == .vcd20 {
            updatedRoot = VcdAuthoringEngine.regenerateVcdControlFiles(root: state.rootFolder, volumeLabel: updatedMeta.volumeLabel)
        }
        var next = state
        next.metadata = updatedMeta
        projectState = next.withSyncedCue(updatedRoot)
    }

    func updateAudioCdMetadata(_ transform: (AudioCdDiscMetadata) -> AudioCdDiscMetadata) {
        let state = projectState
        let updated = transform(state.audioCdMetadata)
        var next = state
        next.audioCdMetadata = updated
        if !updated.albumTitle.isBlank && state.capacityConfig.sectorMode == .audio2352 {
            next.projectName = updated.albumTitle
        }
        next.cueManuallyEdited = false
        projectState = next.withSyncedCue(state.rootFolder, banner: "Updated Audio CD metadata & subcodes")
    }

    func updateAudioTrackMetadata(fileId: String, meta: AudioTrackMetadata) {
        let state = projectState
        var next = state
        next.trackMetadataMap[fileId] = meta
        next.cueManuallyEdited = false
        projectState = next.withSyncedCue(state.rootFolder, banner: "Updated track subcode & metadata")
    }

    private func cueRefreshed(_ next: DiscProjectUiState, previous: DiscProjectUiState) -> DiscProjectUiState {
        var result = next
        if next.fsConfig.outputFormat == .binCue && (!previous.cueManuallyEdited || previous.cueSheetText.isBlank) {
            result.cueSheetText = DiscProjectUiState.buildDefaultCue(
                root: next.rootFolder,
                fsConfig: next.fsConfig,
                capacityConfig: next.capacityConfig,
                volumeLabel: next.metadata.volumeLabel,
                publisherId: next.metadata.publisherId,
                audioCdMeta: next.audioCdMetadata,
                trackMetaMap: next.trackMetadataMap,
                projectName: next.projectName
            )
        }
        return result
    }

    func updateFileSystemConfig(_ transform: (FileSystemConfig) -> FileSystemConfig) {
        let state = projectState
        let updatedFs = transform(state.fsConfig)
        var updatedCap = state.capacityConfig
        updatedCap.sectorMode = updatedFs.sectorMode
        var next = state
        next.fsConfig = updatedFs
        next.capacityConfig = updatedCap
        if updatedFs.sectorMode == .audio2352 { next.bootConfig = BootConfig() }
        projectState = cueRefreshed(next, previous: state)
    }

    func updateCapacityConfig(_ transform: (DiscCapacityConfig) -> DiscCapacityConfig) {
        let state = projectState
        let updatedCap = transform(state.capacityConfig)
        var updatedFs = state.fsConfig
        updatedFs.sectorMode = updatedCap.sectorMode
        var next = state
        next.capacityConfig = updatedCap
        next.fsConfig = updatedFs
        if updatedCap.sectorMode == .audio2352 { next.bootConfig = BootConfig() }
        projectState = cueRefreshed(next, previous: state)
    }

    func applyCapacityWithFeedback(newConfig: DiscCapacityConfig, volumeLabel: String) {
        var state = projectState
        state.metadata.volumeLabel = volumeLabel
        if state.activeTemplate?.id == .vcd20 {
            state.rootFolder = VcdAuthoringEngine.regenerateVcdControlFiles(root: state.rootFolder, volumeLabel: volumeLabel)
        }
        if newConfig.sectorMode == .audio2352 { state.bootConfig = BootConfig() }
        state.capacityConfig = newConfig
        state.fsConfig.sectorMode = newConfig.sectorMode
        state.statusBanner = "Applied \(newConfig.mediaPreset.displayName): "
            + "\(CapacityCalculator.formatBytes(bytes: newConfig.totalUserCapacityBytes)) (\(newConfig.totalSectors) sectors)"
        projectState = state
    }

    func updateBootConfig(_ transform: (BootConfig) -> BootConfig) {
        var state = projectState
        if state.capacityConfig.sectorMode == .audio2352 {
            state.bootConfig = BootConfig()
        } else {
            state.bootConfig = transform(state.bootConfig)
        }
        projectState = state
    }

    // MARK: - Boot image handling

    struct InferredBootSettings {
        var platform: BootPlatform
        var emulationType: BootEmulationType
        var loadSegment: Int
        var sectorsToLoad: Int
        var patchBootInfoTable: Bool
    }

    fileprivate struct BootAttachmentResolution {
        var name: String
        var source: FileContentSource
        var inferred: InferredBootSettings
        var note: String?
    }

    func setBootImageURL(_ url: URL) {
        if projectState.capacityConfig.sectorMode == .audio2352 {
            var state = projectState
            state.bootConfig = BootConfig()
            state.statusBanner = "Bootable Disc is not supported on Audio CD templates."
            projectState = state
            return
        }
        ScopedAccessRegistry.shared.retain(url)
        Task {
            processingMessage = "Processing..... Inspecting boot image..."
            do {
                let resolution = try await DiscForgeViewModel.resolveBootAttachment(url: url)
                var state = projectState
                state.bootConfig.enabled = true
                state.bootConfig.bootImageName = resolution.name
                state.bootConfig.bootImageSource = resolution.source
                state.bootConfig.bootImageSize = resolution.source.sizeBytes
                state.bootConfig.emulationType = resolution.inferred.emulationType
                state.bootConfig.platform = resolution.inferred.platform
                state.bootConfig.loadSegment = resolution.inferred.loadSegment
                state.bootConfig.sectorsToLoad = resolution.inferred.sectorsToLoad
                state.bootConfig.patchBootInfoTable = resolution.inferred.patchBootInfoTable
                let extra = resolution.note.map { " (\($0))" } ?? ""
                state.statusBanner = "Attached boot image: \(resolution.name) (\(resolution.inferred.emulationType.label))\(extra)"
                projectState = state
            } catch {
                projectState.statusBanner = "Failed to inspect boot image: \(error.friendlyMessage)"
            }
            processingMessage = nil
        }
    }

    nonisolated fileprivate static func resolveBootAttachment(url: URL) async throws -> BootAttachmentResolution {
        let info = PickedFileInfo.describe(url)
        let docName = info.name
        let rawSize = info.size
        let sixteenMb = 16 * 1024 * 1024
        let readLimit = (rawSize <= 0 || rawSize <= sixteenMb) ? sixteenMb : 512

        var bytes = [UInt8]()
        var fullyRead = false
        if let stream = try? FileInputByteStream(url: url) {
            bytes = (try? stream.readFully(count: readLimit)) ?? []
            if bytes.count < readLimit {
                fullyRead = true
            } else {
                let extra = (try? stream.read(maxLength: 1)) ?? []
                fullyRead = extra.isEmpty
            }
            stream.close()
        }

        // 1. .IMZ / .ZIP compressed floppy image (PK\x03\x04)
        if bytes.count >= 4 && bytes[0] == 0x50 && bytes[1] == 0x4B && bytes[2] == 0x03 && bytes[3] == 0x04 && fullyRead {
            var extractedName: String? = nil
            var extractedBytes: [UInt8]? = nil
            if let entries = try? ZipArchiveReader.readEntries(from: bytes) {
                for entry in entries where !entry.isDirectory {
                    let lower = entry.name.lowercased()
                    let isFloppyExt = lower.hasSuffix(".ima") || lower.hasSuffix(".img") || lower.hasSuffix(".bin") || lower.hasSuffix(".bif")
                    if extractedBytes == nil || isFloppyExt {
                        extractedName = entry.name.substringAfterLast("/")
                        extractedBytes = entry.data
                        if isFloppyExt { break }
                    }
                }
            }
            if let data = extractedBytes, !data.isEmpty {
                let inferred = inferBootDefaults(
                    filename: extractedName ?? docName,
                    sizeBytes: data.count,
                    header: data,
                    headerLen: min(512, data.count)
                )
                return BootAttachmentResolution(
                    name: extractedName ?? docName,
                    source: .inMemoryBytes(bytes: data),
                    inferred: inferred,
                    note: "Unzipped from .IMZ/.ZIP archive"
                )
            }
        }

        // 2. A full .ISO that already contains an El Torito boot image
        var hasCd001 = false
        if bytes.count >= 32768 + 6 {
            hasCd001 = Array(bytes[32769..<32774]) == Array("CD001".utf8)
        }
        if docName.lowercased().hasSuffix(".iso") || hasCd001 {
            if let extracted = await extractElToritoBootImage(url: url, docName: docName) {
                return extracted
            }
        }

        // 3. Regular boot image (.img / .ima / .bin / .bif / .efi)
        let finalSource: FileContentSource
        if fullyRead && !bytes.isEmpty {
            finalSource = .inMemoryBytes(bytes: bytes)
        } else {
            finalSource = .externalFile(url: url, sizeBytes: rawSize, displayName: docName)
        }
        let inferred = inferBootDefaults(
            filename: docName,
            sizeBytes: finalSource.sizeBytes,
            header: bytes,
            headerLen: min(512, bytes.count)
        )
        return BootAttachmentResolution(name: docName, source: finalSource, inferred: inferred, note: nil)
    }

    nonisolated private static func extractElToritoBootImage(url: URL, docName: String) async -> BootAttachmentResolution? {
        do {
            let reader = IsoImageReader()
            let secSrc = try reader.openPickedFile(url: url)
            defer { secSrc.close() }
            let info = try await reader.inspectImage(source: secSrc, filename: docName, uriString: url.absoluteString)
            guard info.isBootable, let primaryBoot = info.bootEntries.first else { return nil }
            let bootSize = primaryBoot.estimatedSizeBytes.coerceIn(512, 32 * 1024 * 1024)
            let secCount = (bootSize + 2047) / 2048
            var raw = [UInt8]()
            raw.reserveCapacity(bootSize + 2048)
            for s in 0..<secCount {
                raw.append(contentsOf: try secSrc.readSector(lba: primaryBoot.bootImageLba + s))
            }
            let trimmed = raw.count > bootSize ? Array(raw[0..<bootSize]) : raw
            let inferred = InferredBootSettings(
                platform: primaryBoot.platform,
                emulationType: primaryBoot.emulationType,
                loadSegment: primaryBoot.loadSegment,
                sectorsToLoad: primaryBoot.sectorCount.coerceAtLeast(1),
                patchBootInfoTable: primaryBoot.hasBootInfoTable
            )
            return BootAttachmentResolution(
                name: "\(docName.substringBeforeLast("."))_eltorito.img",
                source: .inMemoryBytes(bytes: trimmed),
                inferred: inferred,
                note: "Extracted El Torito boot image from \(docName)"
            )
        } catch {
            return nil
        }
    }

    func attachWorkspaceFileAsBoot(_ file: DiscFile) {
        if projectState.capacityConfig.sectorMode == .audio2352 {
            var state = projectState
            state.bootConfig = BootConfig()
            state.statusBanner = "Bootable Disc is not supported on Audio CD templates."
            projectState = state
            return
        }
        let resolver = streamResolver
        Task {
            processingMessage = "Processing..... Reading \(file.name)..."
            let probe: (bytes: [UInt8], length: Int) = await Task.detached {
                var header = [UInt8]()
                if let stream = try? resolver.openStream(source: file.source) {
                    header = (try? stream.readFully(count: 512)) ?? []
                    stream.close()
                }
                return (header, header.count)
            }.value
            let inferred = DiscForgeViewModel.inferBootDefaults(
                filename: file.name,
                sizeBytes: file.source.sizeBytes,
                header: probe.bytes,
                headerLen: probe.length
            )
            var state = projectState
            state.bootConfig.enabled = true
            state.bootConfig.bootImageName = file.name
            state.bootConfig.bootImageSource = file.source
            state.bootConfig.bootImageSize = file.source.sizeBytes
            state.bootConfig.emulationType = inferred.emulationType
            state.bootConfig.platform = inferred.platform
            state.bootConfig.loadSegment = inferred.loadSegment
            state.bootConfig.sectorsToLoad = inferred.sectorsToLoad
            state.bootConfig.patchBootInfoTable = inferred.patchBootInfoTable
            state.statusBanner = "Attached '\(file.name)' as El Torito boot image (\(inferred.emulationType.label))"
            projectState = state
            processingMessage = nil
        }
    }

    func setSecondaryEfiBootImageURL(_ url: URL) {
        let docFile = FileImportHelper.resolveFile(url: url, parentId: "efi_boot")
        var state = projectState
        state.bootConfig.enabled = true
        state.bootConfig.secondaryEfiSource = docFile.source
        state.bootConfig.secondaryEfiName = docFile.name
        state.bootConfig.secondaryEfiSize = docFile.source.sizeBytes
        state.statusBanner = "Attached secondary UEFI boot image: \(docFile.name)"
        projectState = state
    }

    func clearSecondaryEfiBootImage() {
        var state = projectState
        state.bootConfig.secondaryEfiSource = nil
        state.bootConfig.secondaryEfiName = ""
        state.bootConfig.secondaryEfiSize = 0
        projectState = state
    }

    nonisolated static func inferBootDefaults(
        filename: String,
        sizeBytes: Int,
        header: [UInt8],
        headerLen: Int
    ) -> InferredBootSettings {
        let lower = filename.lowercased()
        let hasBootSig = headerLen >= 512 && header.count >= 512 && header[510] == 0x55 && header[511] == 0xAA
        let bytesPerSec = hasBootSig ? BinaryPrimitives.getU16LE(buf: header, offset: 11) : 0
        let tot16 = hasBootSig ? BinaryPrimitives.getU16LE(buf: header, offset: 19) : 0
        let tot32 = hasBootSig ? BinaryPrimitives.getU32LE(buf: header, offset: 32) : 0
        let fatSectors = tot16 > 0 ? tot16 : tot32

        let isEfiHint = lower.contains("efisys") || lower.contains("efiboot") || lower.hasSuffix(".efi")
        if isEfiHint {
            let rawSecs = (sizeBytes + 511) / 512
            let efiSecs = (rawSecs >= 1 && rawSecs <= 65535) ? rawSecs : 0
            return InferredBootSettings(
                platform: .efi,
                emulationType: .noEmulation,
                loadSegment: 0,
                sectorsToLoad: efiSecs,
                patchBootInfoTable: false
            )
        }

        // Exact floppy sizes or FAT BPB geometry (MS-DOS, Windows 95/98/ME boot disks)
        if sizeBytes == 1_228_800 || (hasBootSig && bytesPerSec == 512 && (2380...2420).contains(fatSectors)) {
            return InferredBootSettings(platform: .x86Bios, emulationType: .floppy120, loadSegment: 0x07C0, sectorsToLoad: 1, patchBootInfoTable: false)
        }
        if sizeBytes == 1_474_560 || (hasBootSig && bytesPerSec == 512 && (2860...2900).contains(fatSectors)) {
            return InferredBootSettings(platform: .x86Bios, emulationType: .floppy144, loadSegment: 0x07C0, sectorsToLoad: 1, patchBootInfoTable: false)
        }
        if sizeBytes == 2_949_120 || (hasBootSig && bytesPerSec == 512 && (5740...5780).contains(fatSectors)) {
            return InferredBootSettings(platform: .x86Bios, emulationType: .floppy288, loadSegment: 0x07C0, sectorsToLoad: 1, patchBootInfoTable: false)
        }

        // MBR partitioned hard disk image (> 3 MB with 0x55AA and a valid partition entry)
        if hasBootSig && sizeBytes > 3_000_000 {
            let partType0 = Int(header[450])
            let partType1 = Int(header[466])
            if partType0 != 0 || partType1 != 0 {
                return InferredBootSettings(platform: .x86Bios, emulationType: .hardDisk, loadSegment: 0x07C0, sectorsToLoad: 1, patchBootInfoTable: false)
            }
        }

        let isIsolinuxOrGrub = lower.contains("isolinux") || lower.contains("syslinux")
            || lower.contains("eltorito") || lower.contains("cdboot")
        if isIsolinuxOrGrub {
            return InferredBootSettings(platform: .x86Bios, emulationType: .noEmulation, loadSegment: 0x07C0, sectorsToLoad: 4, patchBootInfoTable: true)
        }

        // Safe NO_EMULATION fallback: never load more than 64 KB at 0x07C0 in BIOS real mode.
        let safeSectors: Int
        if sizeBytes > 65_536 || sizeBytes <= 0 {
            safeSectors = 4
        } else {
            safeSectors = ((sizeBytes + 511) / 512).coerceIn(1, 128)
        }
        return InferredBootSettings(
            platform: .x86Bios,
            emulationType: .noEmulation,
            loadSegment: 0x07C0,
            sectorsToLoad: safeSectors,
            patchBootInfoTable: false
        )
    }

    // MARK: - Navigation, sorting, search

    func navigateToFolder(_ folderId: String) {
        projectState.currentFolderId = folderId
    }

    func setSort(_ field: DiscSortField) {
        var state = projectState
        state.sortAscending = (state.sortField == field) ? !state.sortAscending : true
        state.sortField = field
        projectState = state
    }

    func setSearchQuery(_ query: String) {
        projectState.searchQuery = query
    }

    // MARK: - Adding / editing tree entries

    private func regenerateVcdIfNeeded(_ root: DiscFolder, state: DiscProjectUiState) -> DiscFolder {
        if state.activeTemplate?.id == .vcd20 {
            return VcdAuthoringEngine.regenerateVcdControlFiles(root: root, volumeLabel: state.metadata.volumeLabel)
        }
        return root
    }

    func addFilesFromURLs(_ urls: [URL]) {
        if urls.isEmpty { return }
        Task {
            processingMessage = "Processing..... Adding \(urls.count) file(s)..."
            let targetId = projectState.currentFolderId
            let files: [DiscEntry] = urls.map { .file(FileImportHelper.resolveFile(url: $0, parentId: targetId)) }
            let currentRoot = projectState.rootFolder
            let conflicts = DiscTreeManager.findConflictingNames(root: currentRoot, targetFolderId: targetId, incoming: files)
            var perEntryActions = [String: FileConflictAction]()
            var batchAction: FileConflictAction? = nil
            let targetName = DiscTreeManager.findFolder(root: currentRoot, folderId: targetId)?.name ?? "ROOT"

            for (idx, conflictName) in conflicts.enumerated() {
                let chosen: FileConflictAction
                if let batch = batchAction {
                    chosen = batch
                } else {
                    let decision = await requestConflictDecision(
                        filename: conflictName,
                        targetLocation: targetName,
                        detailMessage: "\"\(conflictName)\" already exists in this CD folder. Choose Overwrite, Copy, or Cancel.",
                        remainingConflictCount: max(conflicts.count - idx - 1, 0)
                    )
                    if decision.applyToAll { batchAction = decision.action }
                    chosen = decision.action
                }
                perEntryActions[conflictName.lowercased()] = chosen
            }

            let addedCount = files.filter { entry in
                let action = perEntryActions[entry.name.lowercased()]
                return action == nil || action != .cancel
            }.count

            let state = projectState
            var newRoot = DiscTreeManager.addEntriesToFolder(
                root: state.rootFolder,
                targetFolderId: targetId,
                newEntries: files,
                perEntryActions: perEntryActions
            )
            newRoot = regenerateVcdIfNeeded(newRoot, state: state)
            let banner: String
            if conflicts.isEmpty {
                banner = "Added \(files.count) file(s)"
            } else if addedCount == 0 {
                banner = "Cancelled adding conflicting file(s)"
            } else {
                banner = "Processed \(files.count) file(s) (\(addedCount) applied)"
            }
            projectState = state.withSyncedCue(newRoot, banner: banner)
            processingMessage = nil
        }
    }

    func importFolderFromURL(_ folderURL: URL) {
        Task {
            let targetId = projectState.currentFolderId
            processingMessage = "Processing..... Reading folder contents..."
            do {
                let imported = try await FileImportHelper.importFolderTree(url: folderURL, targetParentId: targetId)
                let currentRoot = projectState.rootFolder
                let existing = DiscTreeManager.findEntryInFolderByName(root: currentRoot, folderId: targetId, name: imported.name)
                var action = FileConflictAction.overwrite
                if existing != nil {
                    let decision = await requestConflictDecision(
                        filename: imported.name,
                        targetLocation: DiscTreeManager.findFolder(root: currentRoot, folderId: targetId)?.name ?? "ROOT",
                        detailMessage: "Folder \"\(imported.name)\" already exists in this CD directory. Choose Overwrite, Copy, or Cancel."
                    )
                    action = decision.action
                }
                if action == .cancel {
                    projectState.statusBanner = "Cancelled importing folder '\(imported.name)'"
                    processingMessage = nil
                    return
                }
                let state = projectState
                var newRoot = DiscTreeManager.addEntriesToFolder(
                    root: state.rootFolder,
                    targetFolderId: targetId,
                    newEntries: [.folder(imported)],
                    conflictAction: action
                )
                newRoot = regenerateVcdIfNeeded(newRoot, state: state)
                var next = state
                next.rootFolder = newRoot
                if action == .copy && existing != nil {
                    next.statusBanner = "Copied folder '\(imported.name)'"
                } else {
                    next.statusBanner = "Imported folder '\(imported.name)'"
                }
                projectState = next
            } catch {
                projectState.statusBanner = "Folder import failed: \(error.friendlyMessage)"
            }
            processingMessage = nil
        }
    }

    func createNewFolder(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanName = trimmed.isEmpty ? "New Folder" : trimmed
        let state = projectState
        let existing = DiscTreeManager.findEntryInFolderByName(root: state.rootFolder, folderId: state.currentFolderId, name: cleanName)
        if existing == nil {
            var next = projectState
            next.rootFolder = DiscTreeManager.createSubfolder(root: next.rootFolder, parentId: next.currentFolderId, name: cleanName)
            projectState = next
            return
        }
        Task {
            let decision = await requestConflictDecision(
                filename: cleanName,
                targetLocation: DiscTreeManager.findFolder(root: state.rootFolder, folderId: state.currentFolderId)?.name ?? "ROOT",
                detailMessage: "\"\(cleanName)\" already exists in this folder. Choose Overwrite, Copy, or Cancel."
            )
            if decision.action == .cancel { return }
            var s = projectState
            let newFolder = DiscFolder(id: "dir_\(UUID().uuidString)", name: cleanName, parentId: s.currentFolderId)
            s.rootFolder = DiscTreeManager.addEntriesToFolder(
                root: s.rootFolder,
                targetFolderId: s.currentFolderId,
                newEntries: [.folder(newFolder)],
                conflictAction: decision.action
            )
            projectState = s
        }
    }

    func removeEntry(_ entryId: String) {
        let state = projectState
        var newRoot = DiscTreeManager.removeEntry(root: state.rootFolder, entryId: entryId)
        newRoot = regenerateVcdIfNeeded(newRoot, state: state)
        projectState = state.withSyncedCue(newRoot)
    }

    func renameEntry(_ entryId: String, newName: String) {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty { return }
        let state = projectState
        let conflict = DiscTreeManager.findEntryInFolderByName(root: state.rootFolder, folderId: state.currentFolderId, name: clean)
        let realConflict = (conflict != nil && conflict?.id != entryId) ? conflict : nil
        if realConflict == nil {
            var newRoot = DiscTreeManager.renameEntry(root: state.rootFolder, entryId: entryId, newName: clean)
            newRoot = regenerateVcdIfNeeded(newRoot, state: state)
            projectState = state.withSyncedCue(newRoot)
            return
        }
        guard let conflictEntry = realConflict else { return }
        Task {
            let decision = await requestConflictDecision(
                filename: clean,
                targetLocation: DiscTreeManager.findFolder(root: state.rootFolder, folderId: state.currentFolderId)?.name ?? "ROOT",
                detailMessage: "\"\(clean)\" already exists in this folder. Choose Overwrite, Copy, or Cancel."
            )
            if decision.action == .cancel { return }
            let s = projectState
            var workingRoot = s.rootFolder
            let finalName: String
            switch decision.action {
            case .overwrite:
                workingRoot = DiscTreeManager.removeEntry(root: workingRoot, entryId: conflictEntry.id)
                finalName = clean
            case .copy:
                let folder = DiscTreeManager.findFolder(root: workingRoot, folderId: s.currentFolderId)
                let names = Set((folder?.children ?? []).map { $0.name.lowercased() })
                let targetEntry = folder?.children.first(where: { $0.id == entryId })
                finalName = DiscTreeManager.makeUniqueCopyName(
                    existingNamesLower: names,
                    desiredName: clean,
                    isDirectory: targetEntry?.isFolder ?? false
                )
            case .cancel:
                return
            }
            workingRoot = DiscTreeManager.renameEntry(root: workingRoot, entryId: entryId, newName: finalName)
            workingRoot = regenerateVcdIfNeeded(workingRoot, state: s)
            projectState = s.withSyncedCue(workingRoot)
        }
    }

    func moveEntry(_ entryId: String, destinationFolderId: String) {
        let state = projectState
        let sourceFolder = DiscTreeManager.findFolder(root: state.rootFolder, folderId: state.currentFolderId)
        guard let entry = sourceFolder?.children.first(where: { $0.id == entryId }) else {
            // Entry is not in the current folder (e.g. opened from search); fall back to a plain move.
            var newRoot = DiscTreeManager.moveEntry(root: state.rootFolder, entryId: entryId, destinationFolderId: destinationFolderId)
            newRoot = regenerateVcdIfNeeded(newRoot, state: state)
            projectState = state.withSyncedCue(newRoot)
            return
        }
        let found = DiscTreeManager.findEntryInFolderByName(root: state.rootFolder, folderId: destinationFolderId, name: entry.name)
        let existingInDest = (found != nil && found?.id != entryId) ? found : nil
        if existingInDest == nil {
            var newRoot = DiscTreeManager.moveEntry(root: state.rootFolder, entryId: entryId, destinationFolderId: destinationFolderId)
            newRoot = regenerateVcdIfNeeded(newRoot, state: state)
            projectState = state.withSyncedCue(newRoot)
            return
        }
        Task {
            let decision = await requestConflictDecision(
                filename: entry.name,
                targetLocation: DiscTreeManager.findFolder(root: state.rootFolder, folderId: destinationFolderId)?.name ?? "ROOT",
                detailMessage: "\"\(entry.name)\" already exists in destination folder. Choose Overwrite, Copy, or Cancel."
            )
            if decision.action == .cancel { return }
            let s = projectState
            let withoutEntry = DiscTreeManager.removeEntry(root: s.rootFolder, entryId: entryId)
            var newRoot = DiscTreeManager.addEntriesToFolder(
                root: withoutEntry,
                targetFolderId: destinationFolderId,
                newEntries: [entry],
                conflictAction: decision.action
            )
            newRoot = regenerateVcdIfNeeded(newRoot, state: s)
            projectState = s.withSyncedCue(newRoot)
        }
    }

    func moveEntryOrder(_ entryId: String, delta: Int) {
        let state = projectState
        let newRoot = DiscTreeManager.moveEntryOrder(
            root: state.rootFolder,
            parentFolderId: state.currentFolderId,
            entryId: entryId,
            delta: delta
        )
        projectState = state.withSyncedCue(newRoot)
    }

    func autoFixFilenameIssue(_ issue: FilenameValidationIssue) {
        renameEntry(issue.entryId, newName: issue.suggestedName)
    }

    func clearWorkspace() {
        var state = projectState
        state.rootFolder = DiscFolder(id: "root", name: "ROOT", parentId: nil)
        state.currentFolderId = "root"
        state.searchQuery = ""
        state.statusBanner = "Workspace cleared"
        projectState = state
    }

    // MARK: - CUE sheet editing

    func updateCueSheetText(_ text: String) {
        projectState.cueSheetText = text
        projectState.cueManuallyEdited = true
    }

    func regenerateCueSheetFromTracks() {
        var state = projectState
        state.cueSheetText = DiscProjectUiState.buildDefaultCue(
            root: state.rootFolder,
            fsConfig: state.fsConfig,
            capacityConfig: state.capacityConfig,
            volumeLabel: state.metadata.volumeLabel,
            publisherId: state.metadata.publisherId,
            audioCdMeta: AudioCdDiscMetadata(),
            trackMetaMap: [:],
            projectName: ""
        )
        state.cueManuallyEdited = false
        state.statusBanner = "CUE sheet synced from current project tracks"
        projectState = state
    }

    func loadCueFile(from url: URL) {
        Task {
            processingMessage = "Processing..... Reading .CUE file..."
            do {
                let loaded: (name: String, text: String) = try await Task.detached {
                    let name = PickedFileInfo.describe(url).name
                    let stream = try FileInputByteStream(url: url)
                    defer { stream.close() }
                    let data = try stream.readAll()
                    return (name.isEmpty ? "disc_sheet.cue" : name, String(decoding: data, as: UTF8.self))
                }.value
                var state = projectState
                state.cueSheetText = loaded.text
                state.cueManuallyEdited = true
                state.fsConfig.outputFormat = .binCue
                let lineCount = loaded.text.components(separatedBy: "\n").count
                state.statusBanner = "Loaded '\(loaded.name)' (\(lineCount) lines)"
                projectState = state
            } catch {
                projectState.statusBanner = "Failed to load .CUE: \(error.friendlyMessage)"
            }
            processingMessage = nil
        }
    }

    /// Writes the current CUE text (or a freshly generated default) into `folder/fileName`.
    func saveCueFile(toFolder folder: URL?, fileName: String) {
        let state = projectState
        let text: String
        if state.cueSheetText.isBlank {
            text = DiscProjectUiState.buildDefaultCue(
                root: state.rootFolder,
                fsConfig: state.fsConfig,
                capacityConfig: state.capacityConfig,
                volumeLabel: state.metadata.volumeLabel,
                publisherId: state.metadata.publisherId
            )
        } else {
            text = state.cueSheetText
        }
        Task {
            processingMessage = "Processing..... Saving .CUE file..."
            do {
                let destination = OutputLocation.resolve(folder)
                let finalName = FileImportHelper.uniqueCopyFilename(inDirectory: destination, desiredName: fileName)
                let target = destination.appendingPathComponent(finalName)
                try await Task.detached {
                    let out = try FileOutputByteStream(url: target)
                    defer { try? out.close() }
                    try out.write(Array(text.utf8))
                    try out.flush()
                }.value
                projectState.statusBanner = "Saved .CUE sheet successfully (\(finalName))"
            } catch {
                projectState.statusBanner = "Failed to save .CUE: \(error.friendlyMessage)"
            }
            processingMessage = nil
        }
    }

    // MARK: - Audio conversion

    func convertAudioFileToWav(_ entry: DiscFile, folder: URL?) {
        Task {
            let taskId = "wav_\(nowMillis())"
            processingMessage = "Processing..... Converting '\(entry.name)' to 16-bit 44.1 kHz WAV..."
            beginBackgroundTask(
                taskId: taskId,
                title: "Converting \(entry.name) to WAV",
                message: "Decoding 16-bit 44.1 kHz PCM audio..."
            )
            let destination = OutputLocation.resolve(folder)
            let baseName = entry.name.substringBeforeLast(".", missingDelimiterValue: entry.name)
            let finalName = FileImportHelper.uniqueCopyFilename(inDirectory: destination, desiredName: "\(baseName).wav")
            let target = destination.appendingPathComponent(finalName)
            do {
                let out = try FileOutputByteStream(url: target)
                let wavBytes: Int
                do {
                    wavBytes = try await AudioCdEngine.convertSourceToWav16Bit(
                        streamResolver: streamResolver,
                        source: entry.source,
                        filename: entry.name,
                        outputStream: out
                    )
                    try out.close()
                } catch {
                    try? out.close()
                    throw error
                }
                let summary = CapacityCalculator.formatBytes(bytes: wavBytes)
                projectState.statusBanner = "Converted '\(entry.name)' to 16-bit WAV (\(summary)) as \(finalName)"
                finishBackgroundTask(
                    taskId: taskId,
                    title: "Audio Converted to WAV",
                    message: "\(entry.name) converted to 16-bit WAV (\(summary)).",
                    isSuccess: true
                )
            } catch {
                try? FileManager.default.removeItem(at: target)
                let msg = error.friendlyMessage
                projectState.statusBanner = "WAV conversion failed: \(msg)"
                finishBackgroundTask(
                    taskId: taskId,
                    title: "WAV Conversion Failed",
                    message: "\(entry.name): \(msg)",
                    isSuccess: false
                )
            }
            processingMessage = nil
        }
    }

    // MARK: - Building the image

    /// Starts the image build. Output goes to `folder` (a user-picked, security scoped folder) or to the
    /// default `Documents/DiscForge` folder when `folder` is nil.
    func startImageCreation(folder: URL?, binDisplayName: String, writeCueSidecar: Bool) {
        let state = projectState
        let isAudioCd = state.capacityConfig.sectorMode == .audio2352
        let taskId = "build_\(nowMillis())"
        let jobTitle = isAudioCd ? "Building Audio CD (\(binDisplayName))" : "Mastering \(state.projectName)"

        isBuildDialogMinimized = false
        activeBuildTask?.cancel()
        activeBuildTask = Task { [weak self] in
            guard let self = self else { return }
            await self.runImageBuild(
                state: state,
                folder: folder,
                binDisplayName: binDisplayName,
                writeCueSidecar: writeCueSidecar,
                taskId: taskId,
                jobTitle: jobTitle,
                isAudioCd: isAudioCd
            )
        }
    }

    private func runImageBuild(
        state: DiscProjectUiState,
        folder: URL?,
        binDisplayName: String,
        writeCueSidecar: Bool,
        taskId: String,
        jobTitle: String,
        isAudioCd: Bool
    ) async {
        var succeeded = false
        beginBackgroundTask(taskId: taskId, title: jobTitle, message: "Writing optical sectors in background...")

        let destination = OutputLocation.resolve(folder)
        let binFinalName = FileImportHelper.uniqueCopyFilename(inDirectory: destination, desiredName: binDisplayName)
        let outputURL = destination.appendingPathComponent(binFinalName)
        var cueURL: URL? = nil
        if writeCueSidecar {
            let cueBase = binFinalName.substringBeforeLast(".", missingDelimiterValue: binFinalName)
            let cueName = FileImportHelper.uniqueCopyFilename(inDirectory: destination, desiredName: "\(cueBase).cue")
            cueURL = destination.appendingPathComponent(cueName)
        }

        var outStream: FileOutputByteStream? = nil
        var cueStream: FileOutputByteStream? = nil

        func closeStreams() {
            try? outStream?.close()
            try? cueStream?.close()
            outStream = nil
            cueStream = nil
        }

        do {
            let os = try FileOutputByteStream(url: outputURL)
            outStream = os
            if let cueURL = cueURL {
                cueStream = try FileOutputByteStream(url: cueURL)
            }

            let customCue: String? = (!state.cueSheetText.isBlank && state.cueManuallyEdited) ? state.cueSheetText : nil
            let stream = writerEngine.writeImage(
                root: state.rootFolder,
                fsConfig: state.fsConfig,
                capacityConfig: state.capacityConfig,
                metadata: state.metadata,
                bootConfig: state.bootConfig,
                outputStream: os,
                cueOutputStream: cueStream,
                binFilenameForCue: binFinalName,
                customCueSheetText: customCue,
                audioCdMetadata: state.audioCdMetadata,
                trackMetadataMap: state.trackMetadataMap
            )
            for try await progress in stream {
                buildProgress = progress
                updateBackgroundTaskProgress(taskId: taskId, detail: progress.currentOperation, progressFloat: progress.percentage)
                if progress.isCompleted { succeeded = true }
            }
            try Task.checkCancellation()
            try os.flush()
            try? cueStream?.flush()
            closeStreams()

            if succeeded {
                var completionDetail = "Created \(binFinalName) (\(CapacityCalculator.formatBytes(bytes: buildProgress?.totalBytes ?? 0)))"
                if settings.verifyAfterWrite && cueURL == nil {
                    buildProgress?.currentOperation = "Verifying written ISO structure..."
                    updateBackgroundTaskProgress(taskId: taskId, detail: "Verifying written ISO structure...", progressFloat: 0.99)
                    let reader = imageReader
                    do {
                        let verified: ImageInspectionResult = try await Task.detached {
                            let src = try reader.openPickedFile(url: outputURL)
                            defer { src.close() }
                            return try await reader.inspectImage(source: src, filename: binFinalName, uriString: outputURL.absoluteString)
                        }.value
                        if verified.integrity.isValid {
                            completionDetail = "Completed & Verified: \(verified.fileCount) file(s), \(verified.sectorCount) sectors (\(verified.filesystemSummary))"
                        } else {
                            completionDetail = "Image written with verification notice: \(verified.integrity.summary)"
                        }
                        buildProgress?.currentOperation = completionDetail
                    } catch {
                        // Verification is best effort; the image itself was written successfully.
                    }
                }

                let stats = state.capacityStats
                recentProjects = storageRepo.saveRecentProject(
                    RecentProjectRecord(
                        id: state.projectId,
                        projectName: state.projectName,
                        volumeLabel: state.metadata.volumeLabel,
                        filesystemSummary: state.fsConfig.summaryLabel(),
                        mediaPresetName: state.capacityConfig.mediaPreset.displayName,
                        templateName: state.activeTemplate?.title,
                        fileCount: stats.fileCount,
                        usedBytes: stats.usedDataBytes,
                        updatedAtMillis: nowMillis(),
                        lastOutputUri: outputURL.absoluteString
                    )
                )
                finishBackgroundTask(
                    taskId: taskId,
                    title: isAudioCd ? "Audio CD Completed" : "Disc Image Completed",
                    message: completionDetail,
                    isSuccess: true
                )
            }
        } catch is CancellationError {
            closeStreams()
            try? FileManager.default.removeItem(at: outputURL)
            if let cueURL = cueURL { try? FileManager.default.removeItem(at: cueURL) }
            buildProgress = ImageCreationProgress(
                currentOperation: "Build cancelled. Incomplete output removed.",
                bytesWritten: 0,
                totalBytes: 0,
                currentFilename: "",
                sectorsWritten: 0,
                totalSectors: 0,
                isCancelled: true
            )
            finishBackgroundTask(
                taskId: taskId,
                title: "Disc Build Cancelled",
                message: "\(jobTitle) was cancelled and incomplete files were removed.",
                isSuccess: false
            )
        } catch {
            closeStreams()
            try? FileManager.default.removeItem(at: outputURL)
            if let cueURL = cueURL { try? FileManager.default.removeItem(at: cueURL) }
            let errMsg = error.friendlyMessage
            buildProgress = ImageCreationProgress(
                currentOperation: "Image generation failed",
                bytesWritten: 0,
                totalBytes: 0,
                currentFilename: "",
                sectorsWritten: 0,
                totalSectors: 0,
                errorMessage: errMsg
            )
            finishBackgroundTask(taskId: taskId, title: "Disc Build Failed", message: errMsg, isSuccess: false)
        }
        activeBuildTask = nil
    }

    func cancelImageBuild() {
        activeBuildTask?.cancel()
    }

    func minimizeBuildDialog() {
        isBuildDialogMinimized = true
    }

    func reopenBuildDialog() {
        isBuildDialogMinimized = false
    }

    func dismissBuildProgress() {
        if activeBuildTask == nil {
            buildProgress = nil
            isBuildDialogMinimized = false
        }
    }

    // MARK: - Background processing + notifications

    func beginBackgroundTask(taskId: String, title: String, message: String) {
        activeBackgroundTaskTitles[taskId] = title
        lastOsProgressUpdateMs = 0
        lastOsProgressPercent = -1
        pushProgressNotificationToOs(title: title, detail: message, percent: 0)
    }

    func updateBackgroundTaskProgress(taskId: String, detail: String, progressFloat: Float) {
        let currentTitle = activeBackgroundTaskTitles[taskId] ?? "Processing Optical Disc"
        let clamped = min(max(progressFloat, 0), 1)
        let pct = min(max(Int(clamped * 100), 0), 100)
        let now = nowMillis()
        if now - lastOsProgressUpdateMs >= 400 || abs(pct - lastOsProgressPercent) >= 3 || pct == 100 {
            lastOsProgressUpdateMs = now
            lastOsProgressPercent = pct
            pushProgressNotificationToOs(title: currentTitle, detail: detail, percent: pct)
        }
    }

    private func pushProgressNotificationToOs(title: String, detail: String, percent: Int) {
        if settings.keepAliveForegroundService {
            DiscProcessingService.startOrUpdate(
                title: title,
                detail: detail,
                percent: percent,
                showNotification: settings.showBackgroundProgressNotification
            )
        } else if settings.showBackgroundProgressNotification {
            Task {
                await DiscNotificationHelper.postProgressNotification(title: title, detail: detail, percent: percent)
            }
        }
    }

    func finishBackgroundTask(taskId: String, title: String, message: String, isSuccess: Bool) {
        activeBackgroundTaskTitles.removeValue(forKey: taskId)
        if activeBackgroundTaskTitles.isEmpty {
            DiscProcessingService.stop()
        }
        let playSound = settings.notifyWithDefaultSound
        Task {
            await DiscNotificationHelper.postCompletionNotification(
                taskKey: taskId,
                title: title,
                body: message,
                isSuccess: isSuccess,
                playDefaultSound: playSound
            )
        }
    }

    // MARK: - Settings and misc

    func clearExtractionMessage() {
        extractionProgress = nil
    }

    func clearStatusBanner() {
        projectState.statusBanner = nil
    }

    func updateSettings(_ transform: (AppSettings) -> AppSettings) {
        settings = storageRepo.updateSettings(transform)
    }

    func clearRecentProjects() {
        storageRepo.clearRecentProjects()
        recentProjects = []
    }

    /// Releases open resources (called when the app terminates).
    func shutdown() {
        DiscProcessingService.stop()
        activeSectorSource?.close()
        activeSectorSource = nil
    }
}
