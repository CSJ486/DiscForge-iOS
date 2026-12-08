import Foundation

/// Navigation destinations (Kotlin `AppDestination`).
enum AppDestination: String, CaseIterable, Identifiable, Hashable {
    case dashboard
    case author
    case explorer
    case templates
    case capacity
    case properties
    case floppyCreator = "floppy_creator"
    case converter
    case discutils
    case settings
    case about
    case license
    case openSourceLicenses = "oss_licenses"
    case privacyPolicy = "privacy_policy"

    var id: String { rawValue }
    var route: String { rawValue }

    var label: String {
        switch self {
        case .dashboard: return "Dashboard"
        case .author: return "Author ISO"
        case .explorer: return "Explorer"
        case .templates: return "Templates"
        case .capacity: return "Capacity"
        case .properties: return "Properties"
        case .floppyCreator: return "Floppy Creator"
        case .converter: return "CDs Converter"
        case .discutils: return "DiscUtils"
        case .settings: return "Settings"
        case .about: return "About"
        case .license: return "App License"
        case .openSourceLicenses: return "Open Source Licenses"
        case .privacyPolicy: return "Privacy Policy"
        }
    }
}

/// Converts free text into a safe lower-case file base name (`[a-z0-9_-]`).
func sanitizeFileBaseName(_ raw: String) -> String {
    let cleaned = raw
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .replacingOccurrences(of: "[^a-zA-Z0-9_-]", with: "_", options: .regularExpression)
        .replacingOccurrences(of: "_+", with: "_", options: .regularExpression)
        .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        .lowercased()
    return cleaned.isEmpty ? "disc_image" : cleaned
}

/// The whole authoring project (Kotlin `DiscProjectUiState`).
struct DiscProjectUiState {
    var projectId: String = UUID().uuidString
    var projectName: String = "Untitled Optical Disc"
    var activeTemplate: DiscTemplateSpec? = nil
    var rootFolder: DiscFolder = DiscFolder(id: "root", name: "ROOT", parentId: nil)
    var currentFolderId: String = "root"
    var fsConfig: FileSystemConfig = FileSystemConfig()
    var capacityConfig: DiscCapacityConfig = DiscCapacityConfig()
    var metadata: DiscMetadata = DiscMetadata()
    var audioCdMetadata: AudioCdDiscMetadata = AudioCdDiscMetadata()
    var trackMetadataMap: [String: AudioTrackMetadata] = [:]
    var bootConfig: BootConfig = BootConfig()
    var sortField: DiscSortField = .name
    var sortAscending: Bool = true
    var searchQuery: String = ""
    var preserveLegacyVcdFiles: Bool = true
    var cueSheetText: String = ""
    var cueManuallyEdited: Bool = false
    var statusBanner: String? = nil

    // MARK: Derived values

    var currentFolder: DiscFolder {
        DiscTreeManager.findFolder(root: rootFolder, folderId: currentFolderId) ?? rootFolder
    }

    var breadcrumbs: [DiscFolder] {
        DiscTreeManager.getBreadcrumbs(root: rootFolder, targetFolderId: currentFolderId)
    }

    var displayedEntries: [DiscEntry] {
        if capacityConfig.sectorMode == .audio2352 {
            return currentFolder.children
        }
        return DiscTreeManager.sortEntries(
            entries: currentFolder.children,
            sortField: sortField,
            ascending: sortAscending
        )
    }

    var searchResults: [(first: DiscEntry, second: String)] {
        if searchQuery.isBlank { return [] }
        return DiscTreeManager.searchEntries(root: rootFolder, query: searchQuery)
    }

    var capacityStats: DiscCapacityStats {
        CapacityCalculator.calculate(
            root: rootFolder,
            fsConfig: fsConfig,
            capacityConfig: capacityConfig,
            bootConfig: bootConfig
        )
    }

    var validationIssues: [FilenameValidationIssue] {
        if capacityConfig.sectorMode == .audio2352 { return [] }
        return FilenameValidator.validateTree(root: rootFolder, fsConfig: fsConfig)
    }

    var vcdComplianceNote: String? {
        if activeTemplate?.id == .vcd20 {
            return VcdAuthoringEngine.evaluateVcdCompliance(root: rootFolder, fsConfig: fsConfig)
        }
        return activeTemplate?.complianceNote
    }

    var supportedFormatSpec: DiscSupportedFormatSpec? {
        DiscFormatRules.formatSpecForTemplate(templateId: activeTemplate?.id)
    }

    func suggestedOutputBaseName() -> String {
        func isPlaceholder(_ name: String, includeAudio: Bool) -> Bool {
            if name.isBlank { return true }
            if name.lowercased().hasPrefix("untitled") { return true }
            if name == "New Disc Project" { return true }
            if includeAudio && name == "Audio CD (CD-DA)" { return true }
            return false
        }
        let rawCandidate: String
        if capacityConfig.sectorMode == .audio2352 {
            let fromAlbum = audioCdMetadata.albumTitle.isBlank
                ? (isPlaceholder(projectName, includeAudio: true) ? "" : projectName)
                : audioCdMetadata.albumTitle
            rawCandidate = fromAlbum.isBlank ? metadata.volumeLabel : fromAlbum
        } else {
            rawCandidate = isPlaceholder(projectName, includeAudio: false) ? metadata.volumeLabel : projectName
        }
        return sanitizeFileBaseName(rawCandidate)
    }

    // MARK: CUE sheet helpers

    /// Returns a copy with a new root; regenerates the CUE sheet when it was not edited by hand.
    func withSyncedCue(_ newRoot: DiscFolder, banner: String? = nil) -> DiscProjectUiState {
        var next = self
        let updatedCue: String
        if !cueManuallyEdited && fsConfig.outputFormat == .binCue {
            updatedCue = DiscProjectUiState.buildDefaultCue(
                root: newRoot,
                fsConfig: fsConfig,
                capacityConfig: capacityConfig,
                volumeLabel: metadata.volumeLabel,
                publisherId: metadata.publisherId,
                audioCdMeta: audioCdMetadata,
                trackMetaMap: trackMetadataMap,
                projectName: projectName
            )
        } else {
            updatedCue = cueSheetText
        }
        next.rootFolder = newRoot
        next.cueSheetText = updatedCue
        next.statusBanner = banner ?? statusBanner
        return next
    }

    static func buildDefaultCue(
        root: DiscFolder,
        fsConfig: FileSystemConfig,
        capacityConfig: DiscCapacityConfig,
        volumeLabel: String,
        publisherId: String,
        audioCdMeta: AudioCdDiscMetadata = AudioCdDiscMetadata(),
        trackMetaMap: [String: AudioTrackMetadata] = [:],
        projectName: String = ""
    ) -> String {
        if fsConfig.outputFormat != .binCue { return "" }

        var baseTitle = audioCdMeta.albumTitle
        if baseTitle.isBlank {
            let lowered = projectName.lowercased()
            let isPlaceholder = projectName.isBlank || lowered.hasPrefix("untitled") || projectName == "New Disc Project"
            baseTitle = isPlaceholder ? "" : projectName
        }
        if baseTitle.isBlank { baseTitle = volumeLabel }

        let binName = sanitizeFileBaseName(baseTitle) + ".bin"

        if capacityConfig.sectorMode == .audio2352 {
            let tracks = AudioCdEngine.collectOrderedAudioTracks(root: root)
            let performer: String
            if !audioCdMeta.albumPerformer.isBlank {
                performer = audioCdMeta.albumPerformer
            } else if !publisherId.isBlank {
                performer = publisherId
            } else {
                performer = "Artist"
            }
            return AudioCdEngine.buildAudioCdCueSheet(
                binFilename: binName,
                title: baseTitle.isBlank ? "My Audio Album" : baseTitle,
                performer: performer,
                trackTitles: tracks.map { $0.name },
                trackSectorCounts: tracks.map { AudioCdEngine.estimateAudioCdTrackSectors(file: $0) },
                discMeta: audioCdMeta,
                trackMetaList: tracks.map { trackMetaMap[$0.id] ?? AudioTrackMetadata() }
            )
        }

        let mode: String
        switch capacityConfig.sectorMode {
        case .mode2Form1_2048, .mode2Form2_2324: mode = "MODE2/2352"
        case .audio2352: mode = "AUDIO"
        case .mode1_2048: mode = "MODE1/2352"
        }
        var text = ""
        text += "FILE \"\(binName)\" BINARY\n"
        text += "  TRACK 01 \(mode)\n"
        text += "    INDEX 01 00:00:00\n"
        return text
    }
}
