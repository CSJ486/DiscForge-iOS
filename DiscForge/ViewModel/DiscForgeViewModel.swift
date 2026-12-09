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
    var explorerTaskProgress: ExplorerTaskProgress? = nil
    var audioPreviewState: AudioPreviewState? = nil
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
    var converterDescriptorFilename: String? = nil
    var converterParsedSheet: ParsedCueOrCcdSheet? = nil
    var converterOptions = DiscConversionOptions()
    var converterLastReport: DiscConversionReport? = nil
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
    /// Attached BIN files for multi-file CUE sheets: key (lower-cased filename or "file_idx:N") to (display name, URL).
    @ObservationIgnored var attachedCueBinUrls: [String: (String, URL)] = [:]
    @ObservationIgnored var activeExplorerTask: Task<Void, Never>? = nil
    @ObservationIgnored var audioPreviewTask: Task<Void, Never>? = nil
    @ObservationIgnored var audioPreviewPlayer: AudioCdPreviewPlayer? = nil

    // Tool sources
    @ObservationIgnored var converterSourceURL: URL? = nil
    @ObservationIgnored var converterDescriptorURL: URL? = nil
    @ObservationIgnored var converterTask: Task<Void, Never>? = nil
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
        let defaultAudioMeta: AudioCdDiscMetadata
        switch template.id {
        case .audioCd: defaultAudioMeta = AudioCdDiscMetadata(albumTitle: "My Audio Album", albumPerformer: "Artist")
        case .audioDataCd: defaultAudioMeta = AudioCdDiscMetadata(albumTitle: "Mixed Audio/Data CD", albumPerformer: "Artist")
        default: defaultAudioMeta = AudioCdDiscMetadata()
        }
        let effectiveProjectName = template.id == .audioCd ? "My Audio Album" : template.title
        let initialCue = DiscProjectUiState.buildDefaultCue(
            root: root,
            fsConfig: template.defaultFileSystem,
            capacityConfig: template.defaultCapacity,
            volumeLabel: template.defaultVolumeLabel,
            publisherId: projectState.metadata.publisherId,
            audioCdMeta: defaultAudioMeta,
            trackMetaMap: [:],
            projectName: effectiveProjectName,
            templateId: template.id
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

    func setManualCompressionRatio(_ percent: Int?) {
        var next = projectState
        next.manualCompressionRatioPercent = percent?.coerceIn(1, 100)
        projectState = next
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

    func toggleEnhancedCdExtra(_ enabled: Bool) {
        let state = projectState
        var nextRoot = state.rootFolder
        if enabled {
            let hasExtras = nextRoot.children.contains { entry in
                if case .folder(let f) = entry {
                    return f.name.equalsIgnoreCase("EXTRAS_DATA") || f.name.equalsIgnoreCase("DATA")
                }
                return false
            }
            if !hasExtras {
                nextRoot = DiscTreeManager.createSubfolder(root: nextRoot, parentId: "root", name: "EXTRAS_DATA")
            }
        } else {
            var toRemove = [String]()
            for entry in nextRoot.children {
                if case .folder(let f) = entry, f.name.equalsIgnoreCase("EXTRAS_DATA") {
                    toRemove.append(f.id)
                }
            }
            for id in toRemove {
                nextRoot = DiscTreeManager.removeEntry(root: nextRoot, entryId: id)
            }
        }
        var next = state
        next.audioCdMetadata.isEnhancedCdExtra = enabled
        if DiscTreeManager.findFolder(root: nextRoot, folderId: state.currentFolderId) == nil {
            next.currentFolderId = "root"
        }
        next.cueManuallyEdited = false
        projectState = next.withSyncedCue(
            nextRoot,
            banner: enabled ? "Enhanced CD-Extra session enabled (EXTRAS_DATA/)" : "Enhanced CD-Extra disabled & EXTRAS_DATA/ removed"
        )
    }

    private func projectAudioTracks(_ state: DiscProjectUiState) -> [DiscFile] {
        if state.isMixedAudioDataProject {
            return AudioCdEngine.collectMixedDataAndAudio(root: state.rootFolder).audioTracks
        }
        return AudioCdEngine.collectOrderedAudioTracks(root: state.rootFolder)
    }

    func applyBatchPregapPreset(pauseFrames: Int) {
        let state = projectState
        let safePause = pauseFrames.coerceAtLeast(0)
        let audioTracks = projectAudioTracks(state)
        var next = state
        for file in audioTracks {
            var cur = next.trackMetadataMap[file.id] ?? AudioTrackMetadata()
            cur.index00PauseFrames = safePause
            next.trackMetadataMap[file.id] = cur
        }
        let label = safePause == 0 ? "Gapless (0s)" : String(format: "%.1fs pause", Double(safePause) / 75.0)
        next.cueManuallyEdited = false
        projectState = next.withSyncedCue(state.rootFolder, banner: "Applied \(label) pregap to \(audioTracks.count) track(s)")
    }

    func autoTagAudioTracksFromFilenames() {
        let state = projectState
        let audioTracks = projectAudioTracks(state)
        if audioTracks.isEmpty { return }
        var next = state
        for file in audioTracks {
            var cur = next.trackMetadataMap[file.id] ?? AudioTrackMetadata()
            let parsed = AudioCdEngine.parseTrackMetadataFromFilename(filename: file.name)
            cur.title = parsed.title
            if !parsed.artist.isBlank { cur.performer = parsed.artist }
            next.trackMetadataMap[file.id] = cur
        }
        next.cueManuallyEdited = false
        projectState = next.withSyncedCue(state.rootFolder, banner: "Auto-tagged CD-TEXT for \(audioTracks.count) track(s)")
    }

    func toggleBatchCopyPermitFlag() {
        let state = projectState
        let audioTracks = projectAudioTracks(state)
        if audioTracks.isEmpty { return }
        let allHaveDcp = audioTracks.allSatisfy { (state.trackMetadataMap[$0.id]?.flags ?? []).contains(.dcp) }
        var next = state
        for file in audioTracks {
            var cur = next.trackMetadataMap[file.id] ?? AudioTrackMetadata()
            if allHaveDcp { cur.flags.remove(.dcp) } else { cur.flags.insert(.dcp) }
            next.trackMetadataMap[file.id] = cur
        }
        next.cueManuallyEdited = false
        projectState = next.withSyncedCue(
            state.rootFolder,
            banner: allHaveDcp ? "Cleared DCP Copy-Permit flag on tracks" : "Enabled DCP Copy-Permit on \(audioTracks.count) track(s)"
        )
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
                projectName: next.projectName,
                templateId: next.activeTemplate?.id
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

    private func folderNamed(_ name: String, in root: DiscFolder) -> DiscFolder? {
        for entry in root.children {
            if case .folder(let f) = entry, f.name.equalsIgnoreCase(name) { return f }
        }
        return nil
    }

    private func resolveDataTargetFolderId(_ state: DiscProjectUiState) -> String {
        let current = state.currentFolder
        if state.isMixedAudioDataProject {
            if current.id == "root" || current.name.equalsIgnoreCase("AUDIO_TRACKS") {
                return folderNamed("DATA", in: state.rootFolder)?.id ?? "root"
            }
            return state.currentFolderId
        }
        if state.capacityConfig.sectorMode == .audio2352 && state.audioCdMetadata.isEnhancedCdExtra && current.id == "root" {
            for entry in state.rootFolder.children {
                if case .folder(let f) = entry, f.name.equalsIgnoreCase("EXTRAS_DATA") || f.name.equalsIgnoreCase("DATA") {
                    return f.id
                }
            }
            return "root"
        }
        return state.currentFolderId
    }

    private func ensureSpecialFolder(_ root: DiscFolder, _ folderName: String) -> (DiscFolder, String) {
        if let existing = folderNamed(folderName, in: root) { return (root, existing.id) }
        let updatedRoot = DiscTreeManager.createSubfolder(root: root, parentId: "root", name: folderName)
        let createdId = folderNamed(folderName, in: updatedRoot)?.id ?? "root"
        return (updatedRoot, createdId)
    }

    /// Resolves the folder that data (non-audio) additions should go to; creates DATA/ in mixed-mode projects.
    private func resolveDataTargetAndRoot(_ snap: DiscProjectUiState) -> (root: DiscFolder, targetId: String) {
        var workingRoot = snap.rootFolder
        if snap.isMixedAudioDataProject {
            let resolved = resolveDataTargetFolderId(snap)
            if resolved == "root" {
                let (r, dataId) = ensureSpecialFolder(workingRoot, "DATA")
                workingRoot = r
                return (workingRoot, dataId)
            }
            return (workingRoot, resolved)
        }
        return (workingRoot, resolveDataTargetFolderId(snap))
    }

    private func finalDataTarget(_ state: DiscProjectUiState, fallbackTargetId: String) -> (root: DiscFolder, targetId: String) {
        if state.isMixedAudioDataProject &&
            (state.currentFolder.id == "root" || state.currentFolder.name.equalsIgnoreCase("AUDIO_TRACKS")) {
            let (r, dataId) = ensureSpecialFolder(state.rootFolder, "DATA")
            return (r, dataId)
        }
        return (state.rootFolder, fallbackTargetId)
    }

    func addAudioTracksFromURLs(_ urls: [URL]) {
        if urls.isEmpty { return }
        Task {
            processingMessage = "Processing..... Adding \(urls.count) audio track(s)..."
            defer { processingMessage = nil }
            let initialState = projectState
            var workingRoot = initialState.rootFolder
            let targetId: String
            if initialState.isMixedAudioDataProject {
                let (r, id) = ensureSpecialFolder(workingRoot, "AUDIO_TRACKS")
                workingRoot = r
                targetId = id
            } else if initialState.capacityConfig.sectorMode == .audio2352 {
                targetId = "root"
            } else {
                targetId = resolveDataTargetFolderId(initialState)
            }

            let files: [DiscEntry] = urls.map { .file(FileImportHelper.resolveFile(url: $0, parentId: targetId)) }
            let conflicts = DiscTreeManager.findConflictingNames(root: workingRoot, targetFolderId: targetId, incoming: files)
            var perEntryActions = [String: FileConflictAction]()
            var batchAction: FileConflictAction? = nil
            let targetName = DiscTreeManager.findFolder(root: workingRoot, folderId: targetId)?.name ?? "AUDIO_TRACKS"
            for (idx, conflictName) in conflicts.enumerated() {
                let chosen: FileConflictAction
                if let batch = batchAction {
                    chosen = batch
                } else {
                    let decision = await requestConflictDecision(
                        filename: conflictName,
                        targetLocation: targetName,
                        detailMessage: "\"\(conflictName)\" already exists in audio tracks. Choose Overwrite, Copy, or Cancel.",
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
            var baseRoot = state.rootFolder
            var finalTargetId = targetId
            if state.isMixedAudioDataProject {
                let (r, id) = ensureSpecialFolder(baseRoot, "AUDIO_TRACKS")
                baseRoot = r
                finalTargetId = id
            }
            let newRoot = DiscTreeManager.addEntriesToFolder(
                root: baseRoot,
                targetFolderId: finalTargetId,
                newEntries: files,
                perEntryActions: perEntryActions
            )
            let destNote = state.isMixedAudioDataProject ? " to AUDIO_TRACKS/" : ""
            let banner: String
            if conflicts.isEmpty {
                banner = "Added \(files.count) audio track(s)\(destNote)"
            } else if addedCount == 0 {
                banner = "Cancelled adding conflicting track(s)"
            } else {
                banner = "Processed \(files.count) audio track(s)\(destNote) (\(addedCount) applied)"
            }
            projectState = state.withSyncedCue(newRoot, banner: banner)
        }
    }

    func addFilesFromURLs(_ urls: [URL]) {
        if urls.isEmpty { return }
        Task {
            processingMessage = "Processing..... Adding \(urls.count) file(s)..."
            let snap = projectState
            let resolvedTarget = resolveDataTargetAndRoot(snap)
            let targetId = resolvedTarget.targetId
            let files: [DiscEntry] = urls.map { .file(FileImportHelper.resolveFile(url: $0, parentId: targetId)) }
            let currentRoot = resolvedTarget.root
            let conflicts = DiscTreeManager.findConflictingNames(root: currentRoot, targetFolderId: targetId, incoming: files)
            var perEntryActions = [String: FileConflictAction]()
            var batchAction: FileConflictAction? = nil
            let targetName = DiscTreeManager.findFolder(root: currentRoot, folderId: targetId)?.name ?? "DATA"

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
            let target = finalDataTarget(state, fallbackTargetId: targetId)
            var newRoot = DiscTreeManager.addEntriesToFolder(
                root: target.root,
                targetFolderId: target.targetId,
                newEntries: files,
                perEntryActions: perEntryActions
            )
            newRoot = regenerateVcdIfNeeded(newRoot, state: state)
            let isDataDest = DiscTreeManager.findFolder(root: newRoot, folderId: target.targetId)?.name.equalsIgnoreCase("DATA") ?? false
            let destNote = (state.isMixedAudioDataProject && isDataDest) ? " to DATA/" : ""
            let banner: String
            if conflicts.isEmpty {
                banner = "Added \(files.count) file(s)\(destNote)"
            } else if addedCount == 0 {
                banner = "Cancelled adding conflicting file(s)"
            } else {
                banner = "Processed \(files.count) file(s)\(destNote) (\(addedCount) applied)"
            }
            var nextState = state
            nextState.currentFolderId = target.targetId
            projectState = nextState.withSyncedCue(newRoot, banner: banner)
            processingMessage = nil
        }
    }

    func importFolderFromURL(_ folderURL: URL) {
        Task {
            let snap = projectState
            let resolvedTarget = resolveDataTargetAndRoot(snap)
            let targetId = resolvedTarget.targetId
            processingMessage = "Processing..... Reading folder contents..."
            do {
                let imported = try await FileImportHelper.importFolderTree(url: folderURL, targetParentId: targetId)
                let currentRoot = resolvedTarget.root
                let existing = DiscTreeManager.findEntryInFolderByName(root: currentRoot, folderId: targetId, name: imported.name)
                var action = FileConflictAction.overwrite
                if existing != nil {
                    let decision = await requestConflictDecision(
                        filename: imported.name,
                        targetLocation: DiscTreeManager.findFolder(root: currentRoot, folderId: targetId)?.name ?? "DATA",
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
                let target = finalDataTarget(state, fallbackTargetId: targetId)
                var newRoot = DiscTreeManager.addEntriesToFolder(
                    root: target.root,
                    targetFolderId: target.targetId,
                    newEntries: [.folder(imported)],
                    conflictAction: action
                )
                newRoot = regenerateVcdIfNeeded(newRoot, state: state)
                let isDataDest = DiscTreeManager.findFolder(root: newRoot, folderId: target.targetId)?.name.equalsIgnoreCase("DATA") ?? false
                let destNote = (state.isMixedAudioDataProject && isDataDest) ? " into DATA/" : ""
                var next = state
                next.currentFolderId = target.targetId
                let msg: String
                if action == .copy && existing != nil {
                    msg = "Copied folder '\(imported.name)'\(destNote)"
                } else {
                    msg = "Imported folder '\(imported.name)'\(destNote)"
                }
                projectState = next.withSyncedCue(newRoot, banner: msg)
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
        let resolvedTarget = resolveDataTargetAndRoot(state)
        let workingRoot = resolvedTarget.root
        let targetId = resolvedTarget.targetId
        let existing = DiscTreeManager.findEntryInFolderByName(root: workingRoot, folderId: targetId, name: cleanName)
        if existing == nil {
            let s0 = projectState
            let target = finalDataTarget(s0, fallbackTargetId: targetId)
            let newRoot = DiscTreeManager.createSubfolder(root: target.root, parentId: target.targetId, name: cleanName)
            var next = s0
            next.currentFolderId = target.targetId
            projectState = next.withSyncedCue(newRoot)
            return
        }
        Task {
            let decision = await requestConflictDecision(
                filename: cleanName,
                targetLocation: DiscTreeManager.findFolder(root: workingRoot, folderId: targetId)?.name ?? "DATA",
                detailMessage: "\"\(cleanName)\" already exists in this folder. Choose Overwrite, Copy, or Cancel."
            )
            if decision.action == .cancel { return }
            let s = projectState
            let target = finalDataTarget(s, fallbackTargetId: targetId)
            let newFolder = DiscFolder(id: "dir_\(UUID().uuidString)", name: cleanName, parentId: target.targetId)
            let newRoot = DiscTreeManager.addEntriesToFolder(
                root: target.root,
                targetFolderId: target.targetId,
                newEntries: [.folder(newFolder)],
                conflictAction: decision.action
            )
            var next = s
            next.currentFolderId = target.targetId
            projectState = next.withSyncedCue(newRoot)
        }
    }

    func removeEntry(_ entryId: String) {
        let state = projectState
        var newRoot = DiscTreeManager.removeEntry(root: state.rootFolder, entryId: entryId)
        newRoot = regenerateVcdIfNeeded(newRoot, state: state)
        var next = state
        if DiscTreeManager.findFolder(root: newRoot, folderId: state.currentFolderId) == nil {
            next.currentFolderId = "root"
        }
        let hasExtrasFolder = newRoot.children.contains { entry in
            if case .folder(let f) = entry {
                return f.name.equalsIgnoreCase("EXTRAS_DATA") || f.name.equalsIgnoreCase("DATA")
            }
            return false
        }
        if state.capacityConfig.sectorMode == .audio2352 && state.audioCdMetadata.isEnhancedCdExtra && !hasExtrasFolder {
            next.audioCdMetadata.isEnhancedCdExtra = false
        }
        next.cueManuallyEdited = false
        projectState = next.withSyncedCue(newRoot)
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
        let emptyRoot = DiscFolder(id: "root", name: "ROOT", parentId: nil)
        var restoredRoot = emptyRoot
        if state.isMixedAudioDataProject {
            let (r1, _) = ensureSpecialFolder(emptyRoot, "DATA")
            let (r2, _) = ensureSpecialFolder(r1, "AUDIO_TRACKS")
            restoredRoot = r2
        }
        state.currentFolderId = "root"
        state.searchQuery = ""
        state.trackMetadataMap = [:]
        state.audioCdMetadata.isEnhancedCdExtra = false
        state.cueManuallyEdited = false
        projectState = state.withSyncedCue(restoredRoot, banner: "Workspace cleared")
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
            audioCdMeta: state.audioCdMetadata,
            trackMetaMap: state.trackMetadataMap,
            projectName: state.projectName,
            templateId: state.activeTemplate?.id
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
                publisherId: state.metadata.publisherId,
                audioCdMeta: state.audioCdMetadata,
                trackMetaMap: state.trackMetadataMap,
                projectName: state.projectName,
                templateId: state.activeTemplate?.id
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
        let jobTitle: String
        if state.isMixedAudioDataProject {
            jobTitle = "Building Mixed Audio/Data CD (\(binDisplayName))"
        } else if isAudioCd {
            jobTitle = "Building Audio CD (\(binDisplayName))"
        } else {
            jobTitle = "Mastering \(state.projectName)"
        }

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
                trackMetadataMap: state.trackMetadataMap,
                authoringMode: state.authoringMode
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
        if explorerTaskProgress?.isRunning != true {
            explorerTaskProgress = nil
        }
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
