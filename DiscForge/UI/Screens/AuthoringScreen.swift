import SwiftUI
import UniformTypeIdentifiers

// MARK: - Authoring screen

private enum AuthoringImporter: Identifiable {
    case files, audioFiles, folder, bootImage, secondaryEfi, cueFile
    var id: Int {
        switch self {
        case .files: return 0
        case .folder: return 1
        case .bootImage: return 2
        case .secondaryEfi: return 3
        case .cueFile: return 4
        case .audioFiles: return 5
        }
    }
}

private enum AuthoringExport {
    case wav(DiscFile)
    case cue
}

struct AuthoringScreen: View {
    @Environment(\.palette) private var palette
    @Environment(\.horizontalSizeClass) private var sizeClass
    @ObservedObject var viewModel: DiscForgeViewModel
    var onNavigate: (AppDestination) -> Void = { _ in }
    var onCreateImage: () -> Void = {}

    @State private var selectedTab = 0
    @State private var showNewFolder = false
    @State private var newFolderName = "NewFolder"
    @State private var showClearConfirm = false
    @State private var showAudioDiscMeta = false
    @State private var renameTarget: DiscEntry?
    @State private var renameText = ""
    @State private var showRename = false
    @State private var moveTarget: DiscEntry?
    @State private var infoTarget: DiscEntry?
    @State private var trackMetaTarget: DiscFile?
    @State private var importer: AuthoringImporter?
    @State private var showImporter = false
    @State private var pendingExport: AuthoringExport?
    @State private var showDestination = false
    @State private var dropTargeted = false

    private var state: DiscProjectUiState { viewModel.projectState }
    private var isWide: Bool { sizeClass == .regular }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Picker("Section", selection: $selectedTab) {
                Text("Disc Content").tag(0)
                Text("Filesystem & Info").tag(1)
                Text("Boot & Output").tag(2)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            switch selectedTab {
            case 0:
                DiscContentTab(
                    viewModel: viewModel,
                    isWide: isWide,
                    dropTargeted: dropTargeted,
                    onAddFiles: { present(.files) },
                    onAddAudioFiles: { present(.audioFiles) },
                    onOpenCapacity: { onNavigate(.capacity) },
                    onAddFolder: { present(.folder) },
                    onNewFolder: {
                        newFolderName = "NewFolder"
                        showNewFolder = true
                    },
                    onClear: { showClearConfirm = true },
                    onOpenBootTab: { selectedTab = 2 },
                    onOpenCueTab: { selectedTab = 2 },
                    onAudioMeta: { showAudioDiscMeta = true },
                    onTrackMeta: { trackMetaTarget = $0 },
                    onExportWav: { file in
                        pendingExport = .wav(file)
                        showDestination = true
                    },
                    onRename: { entry in
                        renameTarget = entry
                        renameText = entry.name
                        showRename = true
                    },
                    onMove: { moveTarget = $0 },
                    onInfo: { infoTarget = $0 }
                )
            case 1:
                FilesystemMetadataTab(
                    viewModel: viewModel,
                    onAudioMeta: { showAudioDiscMeta = true },
                    onChangeTemplate: { onNavigate(.templates) }
                )
            default:
                BootAndOutputTab(
                    viewModel: viewModel,
                    onPickBootImage: { present(.bootImage) },
                    onPickSecondaryEfi: { present(.secondaryEfi) },
                    onLoadCue: { present(.cueFile) },
                    onSaveCue: {
                        pendingExport = .cue
                        showDestination = true
                    },
                    onOpenFloppy: { onNavigate(.floppyCreator) },
                    onOpenCapacity: { onNavigate(.capacity) }
                )
            }
        }
        .background(palette.background)
        .dfFileDrop(isTargeted: $dropTargeted) { urls in
            guard !urls.isEmpty else { return false }
            viewModel.addFilesFromURLs(urls)
            return true
        }
        .exportDestinationDialog(isPresented: $showDestination) { folder in
            guard let export = pendingExport else { return }
            pendingExport = nil
            switch export {
            case .wav(let file):
                viewModel.convertAudioFileToWav(file, folder: folder)
            case .cue:
                viewModel.saveCueFile(toFolder: folder, fileName: state.suggestedOutputBaseName() + ".cue")
            }
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: importer == .folder ? [.folder] : [.item],
            allowsMultipleSelection: importer == .files || importer == .audioFiles
        ) { result in
            handleImport(result)
        }
        .dfTextPrompt(
            "Create Folder",
            isPresented: $showNewFolder,
            text: $newFolderName,
            placeholder: "Folder name",
            confirmTitle: "Create",
            onConfirm: { viewModel.createNewFolder(newFolderName) }
        )
        .dfTextPrompt(
            "Rename Item",
            isPresented: $showRename,
            text: $renameText,
            placeholder: "New name",
            confirmTitle: "Save",
            onConfirm: {
                if let entry = renameTarget { viewModel.renameEntry(entry.id, newName: renameText) }
                renameTarget = nil
            },
            onCancel: { renameTarget = nil }
        )
        .alert("Clear Workspace", isPresented: $showClearConfirm) {
            Button("Clear", role: .destructive) { viewModel.clearWorkspace() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Remove all files and folders from this authoring session?")
        }
        .sheet(item: $moveTarget) { entry in
            MoveSheet(root: state.rootFolder, entry: entry) { destination in
                viewModel.moveEntry(entry.id, destinationFolderId: destination)
                moveTarget = nil
            } onClose: {
                moveTarget = nil
            }
        }
        .sheet(item: $infoTarget) { entry in
            EntryInfoSheet(entry: entry) { infoTarget = nil }
        }
        .sheet(isPresented: $showAudioDiscMeta) {
            AudioCdDiscMetadataSheet(initial: state.audioCdMetadata, suggestedDiscId: suggestedDiscId) { updated in
                viewModel.updateAudioCdMetadata { _ in updated }
                showAudioDiscMeta = false
            } onCancel: {
                showAudioDiscMeta = false
            }
        }
        .sheet(item: $trackMetaTarget) { file in
            AudioTrackMetadataSheet(
                trackFilename: file.name,
                initial: state.trackMetadataMap[file.id] ?? AudioTrackMetadata()
            ) { updated in
                viewModel.updateAudioTrackMetadata(fileId: file.id, meta: updated)
                trackMetaTarget = nil
            } onCancel: {
                trackMetaTarget = nil
            }
        }
    }

    private var suggestedDiscId: String {
        let tracks: [DiscFile]
        if state.isMixedAudioDataProject {
            tracks = AudioCdEngine.collectMixedDataAndAudio(root: state.rootFolder).audioTracks
        } else {
            tracks = AudioCdEngine.collectOrderedAudioTracks(root: state.rootFolder)
        }
        return AudioCdEngine.computeCddbDiscId(trackSectorCounts: tracks.map { AudioCdEngine.estimateAudioCdTrackSectors(file: $0) })
    }

    private func present(_ kind: AuthoringImporter) {
        importer = kind
        showImporter = true
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let first = urls.first else { return }
        switch importer {
        case .files: viewModel.addFilesFromURLs(urls)
        case .audioFiles: viewModel.addAudioTracksFromURLs(urls)
        case .folder: viewModel.importFolderFromURL(first)
        case .bootImage: viewModel.setBootImageURL(first)
        case .secondaryEfi: viewModel.setSecondaryEfiBootImageURL(first)
        case .cueFile: viewModel.loadCueFile(from: first)
        case .none: break
        }
    }

    private var topBar: some View {
        let isBinCue = state.fsConfig.outputFormat == .binCue
        let subtitle: String
        if state.isMixedAudioDataProject {
            subtitle = "Audio / Data CD (Mixed-Mode Track 01 + Audio) • BIN + CUE"
        } else if isBinCue && state.capacityConfig.sectorMode == .audio2352 && state.audioCdMetadata.isEnhancedCdExtra {
            subtitle = "Enhanced Audio CD (CD-Extra Session 2) • BIN + CUE"
        } else if isBinCue && state.capacityConfig.sectorMode == .audio2352 {
            subtitle = "Audio CD (CD-DA 16-bit PCM) • BIN + CUE"
        } else {
            subtitle = "\(state.fsConfig.summaryLabel()) • \(state.fsConfig.outputFormat.fileExtension.uppercased())"
        }
        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text((state.projectName.isBlank || state.projectName == "Untitled Optical Disc") ? "Untitled Optical Disc" : state.projectName)
                    .font(DiscForgeFont.titleMedium())
                    .foregroundStyle(palette.onSurface)
                    .lineLimit(1)
                Text(subtitle)
                    .font(DiscForgeFont.labelSmall())
                    .foregroundStyle(palette.primary)
                    .lineLimit(1)
            }
            HStack(spacing: 8) {
                DFSecondaryButton(title: "Capacity", systemImage: "slider.horizontal.3") { onNavigate(.capacity) }
                DFPrimaryButton(
                    title: isBinCue ? "Create BIN+CUE" : "Create ISO",
                    systemImage: "opticaldisc",
                    enabled: !state.capacityStats.exceedsCapacity
                ) { onCreateImage() }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surfaceContainerLow)
    }
}

// MARK: - Shared small helpers

private struct TintedCard<Content: View>: View {
    let tint: Color
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) { content() }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: DiscForgeRadius.medium, style: .continuous))
    }
}

private struct PillButton: View {
    @Environment(\.palette) private var palette
    let title: String
    var systemImage: String? = nil
    var prominent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage = systemImage { Image(systemName: systemImage) }
                Text(title).font(DiscForgeFont.labelLarge()).lineLimit(1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .foregroundStyle(prominent ? palette.onPrimary : palette.primary)
            .background(prominent ? palette.primary : Color.clear, in: Capsule())
            .overlay(Capsule().stroke(palette.outline, lineWidth: prominent ? 0 : 1))
        }
        .buttonStyle(.plain)
    }
}

private struct ToggleRow: View {
    @Environment(\.palette) private var palette
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool
    var enabled = true

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(DiscForgeFont.bodyMedium()).foregroundStyle(palette.onSurface)
                if let subtitle = subtitle {
                    Text(subtitle).font(DiscForgeFont.labelSmall()).foregroundStyle(palette.onSurfaceVariant)
                }
            }
            Spacer(minLength: 8)
            Toggle("", isOn: $isOn).labelsHidden().disabled(!enabled)
        }
    }
}

// MARK: - Tab 1: content

private struct DiscContentTab: View {
    @Environment(\.palette) private var palette
    @ObservedObject var viewModel: DiscForgeViewModel
    let isWide: Bool
    let dropTargeted: Bool
    let onAddFiles: () -> Void
    let onAddAudioFiles: () -> Void
    let onOpenCapacity: () -> Void
    let onAddFolder: () -> Void
    let onNewFolder: () -> Void
    let onClear: () -> Void
    let onOpenBootTab: () -> Void
    let onOpenCueTab: () -> Void
    let onAudioMeta: () -> Void
    let onTrackMeta: (DiscFile) -> Void
    let onExportWav: (DiscFile) -> Void
    let onRename: (DiscEntry) -> Void
    let onMove: (DiscEntry) -> Void
    let onInfo: (DiscEntry) -> Void

    private var state: DiscProjectUiState { viewModel.projectState }
    private var isAudioCd: Bool { state.capacityConfig.sectorMode == .audio2352 }
    private var isMixedCd: Bool { state.isMixedAudioDataProject }
    private var isAudioCapable: Bool { isAudioCd || isMixedCd }
    private var isEnhanced: Bool { state.audioCdMetadata.isEnhancedCdExtra }
    private var showFolderSidebar: Bool { !isAudioCd || isEnhanced || isMixedCd }
    private var isInMixedAudioTracks: Bool { isMixedCd && state.currentFolder.name.equalsIgnoreCase("AUDIO_TRACKS") }
    private var isInPureAudioTracks: Bool {
        isAudioCd && !state.currentFolder.name.equalsIgnoreCase("EXTRAS_DATA") && state.currentFolderId == "root"
    }
    private var isTrackRowAudio: Bool { isInPureAudioTracks || isInMixedAudioTracks }

    private var audioTracksList: [DiscFile] {
        if isMixedCd { return AudioCdEngine.collectMixedDataAndAudio(root: state.rootFolder).audioTracks }
        return AudioCdEngine.collectOrderedAudioTracks(root: state.rootFolder)
    }

    private var entries: [DiscEntry] {
        state.searchQuery.isBlank ? state.displayedEntries : state.searchResults.map { $0.first }
    }

    var body: some View {
        HStack(spacing: 0) {
            if isWide && showFolderSidebar {
                folderSidebar
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    DiscCapacityMeterCard(stats: state.capacityStats, capacityConfig: state.capacityConfig, onChangeCapacityClick: onOpenCapacity)
                    AuthorCompressionRatioCard(
                        estimate: state.compressionEstimate,
                        onSetManualRatio: { viewModel.setManualCompressionRatio($0) }
                    )
                    notices
                    if isAudioCapable { audioControls }
                    toolbar
                    searchAndSort
                    breadcrumbs
                    validation
                    entryList
                }
                .padding(14)
            }
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(palette.primary, lineWidth: dropTargeted ? 2 : 0)
            )
        }
    }

    private var folderSidebar: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                Text("Directory Tree")
                    .font(DiscForgeFont.titleSmall())
                    .foregroundStyle(palette.onSurface)
                    .padding(.bottom, 6)
                ForEach(Array(DiscTreeManager.getAllFolders(root: state.rootFolder).enumerated()), id: \.offset) { _, item in
                    let selected = item.first.id == state.currentFolderId
                    Button {
                        viewModel.navigateToFolder(item.first.id)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "folder")
                            Text(item.second).font(DiscForgeFont.bodySmall()).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 40)
                        .foregroundStyle(selected ? palette.onPrimaryContainer : palette.onSurface)
                        .background(selected ? palette.primaryContainer : Color.clear, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(12)
        }
        .frame(width: 240)
        .background(palette.surfaceContainerLow)
    }

    @ViewBuilder
    private var notices: some View {
        if let spec = state.supportedFormatSpec {
            DFCard(fill: \.secondaryContainer, spacing: 4, padding: 12) {
                HStack(spacing: 6) {
                    Image(systemName: isAudioCd ? "waveform" : "film")
                    Text(spec.title).font(DiscForgeFont.labelLarge())
                }
                .foregroundStyle(palette.onSecondaryContainer)
                Text(spec.summary)
                    .font(DiscForgeFont.bodySmall())
                    .foregroundStyle(palette.onSecondaryContainer)
            }
        }
        if let note = state.vcdComplianceNote {
            DFCard(fill: \.tertiaryContainer, spacing: 4, padding: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle")
                    Text(note).font(DiscForgeFont.bodySmall())
                }
                .foregroundStyle(palette.onTertiaryContainer)
            }
        }
        if state.bootConfig.enabled && state.bootConfig.bootImageSource == nil {
            TintedCard(tint: palette.warning) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(palette.warning)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("El Torito Boot Image Missing")
                            .font(DiscForgeFont.titleSmall())
                            .foregroundStyle(palette.onSurface)
                        Text("Select a .img/.ima/.imz/.bin/.efi boot image (or build a DOS floppy in Floppy Creator) so VMs can boot this disc.")
                            .font(DiscForgeFont.bodySmall())
                            .foregroundStyle(palette.onSurface)
                    }
                    Button("Boot Setup", action: onOpenBootTab)
                        .font(DiscForgeFont.labelLarge())
                }
            }
        }
    }

    private var toolbar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if isMixedCd {
                    PillButton(title: "Add Files", systemImage: "doc.badge.plus", prominent: true, action: onAddFiles)
                    PillButton(title: "Add Folder", systemImage: "folder.badge.plus", action: onAddFolder)
                    PillButton(title: "New Folder", systemImage: "folder.fill.badge.plus", action: onNewFolder)
                    PillButton(title: "Add Audio Files", systemImage: "music.note.list", prominent: true, action: onAddAudioFiles)
                    PillButton(title: "Album & Subcodes", systemImage: "opticaldisc", action: onAudioMeta)
                    if state.fsConfig.outputFormat == .binCue {
                        PillButton(title: "Edit .CUE", systemImage: "square.and.pencil", action: onOpenCueTab)
                    }
                } else {
                    PillButton(
                        title: isAudioCd ? "Add Audio Tracks" : "Add Files",
                        systemImage: "doc.badge.plus",
                        prominent: true,
                        action: isAudioCd ? onAddAudioFiles : onAddFiles
                    )
                    if !isAudioCd || isEnhanced {
                        if isAudioCd {
                            PillButton(title: "Add Files", systemImage: "doc.badge.plus", action: onAddFiles)
                        }
                        PillButton(title: "Add Folder", systemImage: "folder.badge.plus", action: onAddFolder)
                    }
                    if isAudioCd {
                        PillButton(title: "Album & Subcodes", systemImage: "opticaldisc", action: onAudioMeta)
                    }
                    if state.fsConfig.outputFormat == .binCue {
                        PillButton(title: "Edit .CUE", systemImage: "square.and.pencil", action: onOpenCueTab)
                    }
                    if !isAudioCd || isEnhanced {
                        PillButton(title: "New Folder", systemImage: "folder.fill.badge.plus", action: onNewFolder)
                    }
                }
                if !state.rootFolder.children.isEmpty {
                    PillButton(title: "Clear All", systemImage: "trash", action: onClear)
                }
            }
        }
    }

    @ViewBuilder
    private var audioControls: some View {
        let tracks = audioTracksList
        let totalSectors = tracks.reduce(0) { $0 + AudioCdEngine.estimateAudioCdTrackSectors(file: $1) }
        let allDcp = !tracks.isEmpty && tracks.allSatisfy { (state.trackMetadataMap[$0.id]?.flags ?? []).contains(.dcp) }
        DFCard(fill: \.surfaceContainerLow, spacing: 8, padding: 12) {
            if isAudioCd {
                ToggleRow(
                    title: "Enhanced Audio CD (CD-Extra / Blue Book)",
                    subtitle: "Adds Session 2 bonus data files (EXTRAS_DATA/) alongside Red Book Audio tracks.",
                    isOn: Binding(
                        get: { state.audioCdMetadata.isEnhancedCdExtra },
                        set: { viewModel.toggleEnhancedCdExtra($0) }
                    )
                )
                if isEnhanced {
                    let extras = state.rootFolder.children.compactMap { $0.asFolder }
                        .first { $0.name.equalsIgnoreCase("EXTRAS_DATA") || $0.name.equalsIgnoreCase("DATA") }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            DFChip(title: "Audio Tracks (ROOT) (\(tracks.count))", selected: state.currentFolderId == "root") {
                                viewModel.navigateToFolder("root")
                            }
                            if let extras = extras {
                                DFChip(title: "Session 2: EXTRAS_DATA/ (\(extras.children.count))", selected: state.currentFolderId == extras.id) {
                                    viewModel.navigateToFolder(extras.id)
                                }
                            }
                        }
                    }
                }
            } else if isMixedCd {
                let dataFolder = state.rootFolder.children.compactMap { $0.asFolder }.first { $0.name.equalsIgnoreCase("DATA") }
                let audioFolder = state.rootFolder.children.compactMap { $0.asFolder }.first { $0.name.equalsIgnoreCase("AUDIO_TRACKS") }
                Text("Mixed-Mode CD: Track 01 Data (MODE1/2352) + Audio Tracks 02..N")
                    .font(DiscForgeFont.titleSmall())
                    .foregroundStyle(palette.onSurface)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if let dataFolder = dataFolder {
                            DFChip(title: "Track 01: DATA/ (\(dataFolder.children.count))", selected: state.currentFolderId == dataFolder.id) {
                                viewModel.navigateToFolder(dataFolder.id)
                            }
                        }
                        if let audioFolder = audioFolder {
                            DFChip(title: "Tracks 02+: AUDIO_TRACKS/ (\(audioFolder.children.count))", selected: state.currentFolderId == audioFolder.id) {
                                viewModel.navigateToFolder(audioFolder.id)
                            }
                        }
                    }
                }
            }

            if !tracks.isEmpty {
                HStack {
                    Text("\(tracks.count) Audio Track(s)")
                        .font(DiscForgeFont.labelMedium())
                        .foregroundStyle(palette.onSecondaryContainer)
                    Spacer(minLength: 4)
                    Text("Est. Runtime: \(AudioCdEngine.formatCdMsf(sectorOffset: totalSectors))")
                        .font(DiscForgeFont.labelMedium())
                        .foregroundStyle(palette.primary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(palette.secondaryContainer.opacity(0.55), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Text("Track Pregap Preset:")
                        .font(DiscForgeFont.labelMedium())
                        .foregroundStyle(palette.onSurfaceVariant)
                    PillButton(title: "Gapless (0s)") { viewModel.applyBatchPregapPreset(pauseFrames: 0) }
                    PillButton(title: "Standard (2s Pause)") { viewModel.applyBatchPregapPreset(pauseFrames: 150) }
                    if !tracks.isEmpty {
                        PillButton(title: "Auto-Tag Titles", systemImage: "wand.and.stars", prominent: true) {
                            viewModel.autoTagAudioTracksFromFilenames()
                        }
                        DFChip(title: "Copy-Permit (DCP)", selected: allDcp) {
                            viewModel.toggleBatchCopyPermitFlag()
                        }
                    }
                }
            }
        }
    }

    private var searchAndSort: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(palette.onSurfaceVariant)
                TextField("Search disc files...", text: Binding(
                    get: { state.searchQuery },
                    set: { viewModel.setSearchQuery($0) }
                ))
                .font(DiscForgeFont.bodyMedium())
                .textInputAutocapitalization(.never)
                .dfAutocorrectionDisabled()
                if !state.searchQuery.isEmpty {
                    Button { viewModel.setSearchQuery("") } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(palette.onSurfaceVariant)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(palette.surfaceContainerLow, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.outline, lineWidth: 1))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Text("Sort:").font(DiscForgeFont.labelMedium()).foregroundStyle(palette.onSurfaceVariant)
                    sortChip(.name, "Name")
                    sortChip(.size, "Size")
                    sortChip(.type, "Type")
                }
            }
        }
    }

    private func sortChip(_ field: DiscSortField, _ label: String) -> some View {
        let selected = state.sortField == field
        let arrow = state.sortAscending ? "↑" : "↓"
        return DFChip(title: selected ? "\(label) \(arrow)" : label, selected: selected) {
            viewModel.setSort(field)
        }
    }

    private var breadcrumbs: some View {
        HStack {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(Array(state.breadcrumbs.enumerated()), id: \.element.id) { idx, folder in
                        if idx > 0 {
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(palette.onSurfaceVariant)
                        }
                        Button(folder.parentId == nil ? "/" : folder.name) {
                            viewModel.navigateToFolder(folder.id)
                        }
                        .font(DiscForgeFont.labelLarge())
                    }
                }
            }
            Text("\(entries.count) items")
                .font(DiscForgeFont.labelSmall())
                .foregroundStyle(palette.onSurfaceVariant)
        }
    }

    @ViewBuilder
    private var validation: some View {
        if let first = state.validationIssues.first {
            TintedCard(tint: first.severity == .error ? palette.error : palette.warning) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(state.validationIssues.count) filesystem naming notice(s)")
                            .font(DiscForgeFont.titleSmall())
                            .foregroundStyle(palette.onSurface)
                        Text("\(first.originalName): \(first.reason)")
                            .font(DiscForgeFont.bodySmall())
                            .foregroundStyle(palette.onSurface)
                    }
                    Spacer(minLength: 4)
                    if first.suggestedName != first.originalName {
                        Button("Auto-Fix") { viewModel.autoFixFilenameIssue(first) }
                            .font(DiscForgeFont.labelLarge())
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var entryList: some View {
        if entries.isEmpty {
            DFCard(fill: \.surfaceContainerLow, spacing: 8, padding: 24) {
                VStack(spacing: 8) {
                    Image(systemName: "icloud.and.arrow.up")
                        .font(.system(size: 36))
                        .foregroundStyle(palette.primary)
                    Text(dropTargeted
                         ? (isAudioCd ? "Drop audio tracks here" : "Drop files here to add to disc")
                         : (isAudioCd ? "No audio tracks yet" : "Folder is empty"))
                        .font(DiscForgeFont.titleMedium())
                        .foregroundStyle(palette.onSurface)
                    Text(isAudioCd
                         ? "Tap Add Audio Tracks or drag & drop .wav (16-bit), .mp3, .aiff/.aif, .m4a, .wma, .flac, or .ogg tracks. Audio CDs use sequential tracks without folders."
                         : "Tap Add Files, Add Folder, or drag and drop files directly into this workspace.")
                        .font(DiscForgeFont.bodySmall())
                        .foregroundStyle(palette.onSurfaceVariant)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
            }
        } else {
            ForEach(Array(entries.enumerated()), id: \.element.id) { idx, entry in
                entryRow(idx: idx, entry: entry)
            }
        }
    }

    private func entryRow(idx: Int, entry: DiscEntry) -> some View {
        let file = entry.asFile
        let isAudioEntry = isTrackRowAudio && file != nil
        let trackNumber: Int? = {
            guard isAudioEntry else { return nil }
            let ordinal = entries.prefix(idx + 1).filter { $0.asFile != nil }.count
            return isMixedCd ? ordinal + 1 : ordinal
        }()
        let trackMeta: AudioTrackMetadata? = isAudioEntry ? state.trackMetadataMap[entry.id] : nil
        let canReorder = isAudioEntry && state.searchQuery.isBlank
        let canMoveUp = entries.prefix(idx).contains { $0.asFile != nil } || (!isAudioEntry && idx > 0)
        let rowIsAudioCd = isAudioCd && !isEnhanced
        let isAudioFile = file.map { DiscFormatRules.isAudioTrackExtension(ext: $0.fileExtension) } ?? false

        var title = entry.name
        if let n = trackNumber {
            let metaTitle = (trackMeta?.title).flatMap { $0.isBlank ? nil : $0 } ?? entry.name
            title = String(format: "Track %02d • %@", n, metaTitle)
        }

        let subtitle: String
        switch entry {
        case .folder(let folder):
            subtitle = "\(folder.children.count) items • \(CapacityCalculator.formatBytes(bytes: DiscTreeManager.computeFolderSize(folder: folder)))"
        case .file(let f):
            let extLabel = f.fileExtension.isBlank ? "FILE" : f.fileExtension
            var estMsf = ""
            if trackNumber != nil {
                let msf = AudioCdEngine.formatCdMsf(sectorOffset: AudioCdEngine.estimateAudioCdTrackSectors(file: f))
                if let r = msf.range(of: ":", options: .backwards) { estMsf = " • ~" + String(msf[..<r.lowerBound]) }
            }
            var audioTag = ""
            if trackNumber != nil && DiscFormatRules.isWavExtension(ext: f.fileExtension) {
                audioTag = " • 16-bit WAV ready"
            } else if trackNumber != nil && isAudioFile {
                audioTag = " • Auto-converts to 16-bit WAV PCM"
            }
            var parts: [String] = []
            if let m = trackMeta {
                if !m.performer.isBlank { parts.append(m.performer) }
                if !m.isrc.isBlank { parts.append("ISRC:\(m.isrc)") }
                if !m.flags.isEmpty { parts.append("FLAGS:" + m.flags.map { $0.code }.sorted().joined(separator: ",")) }
                if !m.pregapMsf.isBlank { parts.append("PREGAP \(m.pregapMsf)") }
            }
            let extra = parts.isEmpty ? "" : " • " + parts.joined(separator: " • ")
            subtitle = "\(extLabel) • \(CapacityCalculator.formatBytes(bytes: f.source.sizeBytes))\(estMsf)\(audioTag)\(extra)"
        }

        let icon: String
        if entry.isFolder { icon = "folder.fill" } else if isAudioFile { icon = "waveform" } else { icon = "doc.fill" }

        return DFCard(fill: \.surfaceContainer, spacing: 8, padding: 10) {
            HStack(spacing: 10) {
                Button {
                    if let folder = entry.asFolder { viewModel.navigateToFolder(folder.id) } else { onInfo(entry) }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: icon)
                            .foregroundStyle(entry.isFolder ? palette.tertiary : palette.primary)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title)
                                .font(DiscForgeFont.titleSmall())
                                .foregroundStyle(palette.onSurface)
                                .lineLimit(1)
                            Text(subtitle)
                                .font(DiscForgeFont.labelSmall())
                                .foregroundStyle(palette.onSurfaceVariant)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if canReorder {
                    Button { viewModel.moveEntryOrder(entry.id, delta: -1) } label: {
                        Image(systemName: "arrow.up").frame(width: 32, height: 32)
                    }
                    .disabled(!canMoveUp)
                    .accessibilityLabel("Move track up")
                    Button { viewModel.moveEntryOrder(entry.id, delta: 1) } label: {
                        Image(systemName: "arrow.down").frame(width: 32, height: 32)
                    }
                    .disabled(idx >= entries.count - 1)
                    .accessibilityLabel("Move track down")
                }

                Menu {
                    if isAudioEntry, let f = file {
                        Button { onTrackMeta(f) } label: { Label("Metadata & Subcodes", systemImage: "square.and.pencil") }
                    }
                    if let f = file, isAudioFile {
                        Button { onExportWav(f) } label: { Label("Convert & Export 16-bit WAV", systemImage: "arrow.triangle.2.circlepath") }
                    }
                    Button { onRename(entry) } label: { Label("Rename", systemImage: "pencil") }
                    if !rowIsAudioCd {
                        Button { onMove(entry) } label: { Label("Move to Folder", systemImage: "folder") }
                    }
                    Button { onInfo(entry) } label: { Label("File Info", systemImage: "info.circle") }
                    Button(role: .destructive) { viewModel.removeEntry(entry.id) } label: { Label("Remove", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .frame(width: 32, height: 32)
                        .foregroundStyle(palette.primary)
                }
                .accessibilityLabel("Item actions")
            }
        }
    }
}

// MARK: - Tab 2: filesystem & metadata

private struct FilesystemMetadataTab: View {
    @Environment(\.palette) private var palette
    @ObservedObject var viewModel: DiscForgeViewModel
    let onAudioMeta: () -> Void
    let onChangeTemplate: () -> Void

    private var state: DiscProjectUiState { viewModel.projectState }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if state.capacityConfig.sectorMode == .audio2352 || state.isMixedAudioDataProject {
                    audioCard
                }
                HStack {
                    Text("Volume & Project Metadata")
                        .font(DiscForgeFont.titleMedium())
                        .foregroundStyle(palette.onSurface)
                    Spacer()
                    Button("Change Template", action: onChangeTemplate)
                        .font(DiscForgeFont.labelLarge())
                }
                DFTextField(title: "Project Name", text: Binding(
                    get: { state.projectName },
                    set: { viewModel.updateProjectName($0) }
                ), autocapitalization: .words)
                DFTextField(title: "Disc Volume Label", text: Binding(
                    get: { state.metadata.volumeLabel },
                    set: { v in viewModel.updateMetadata { var m = $0; m.volumeLabel = v; return m } }
                ), autocapitalization: .characters)
                DFTextField(title: "System Identifier", text: Binding(
                    get: { state.metadata.systemId },
                    set: { v in viewModel.updateMetadata { var m = $0; m.systemId = v; return m } }
                ))
                DFTextField(title: "Publisher Identifier", text: Binding(
                    get: { state.metadata.publisherId },
                    set: { v in viewModel.updateMetadata { var m = $0; m.publisherId = v; return m } }
                ))
                DFTextField(title: "Application Identifier", text: Binding(
                    get: { state.metadata.applicationId },
                    set: { v in viewModel.updateMetadata { var m = $0; m.applicationId = v; return m } }
                ))

                Divider()
                Text("Filesystem Architecture")
                    .font(DiscForgeFont.titleMedium())
                    .foregroundStyle(palette.onSurface)
                ForEach(FileSystemPreset.allCases) { preset in
                    DFRadioRow(
                        title: preset.displayName,
                        subtitle: preset.description,
                        selected: state.fsConfig.preset == preset
                    ) {
                        viewModel.updateFileSystemConfig { var c = $0; c.preset = preset; return c }
                    }
                }

                if state.fsConfig.usesIso9660 {
                    Text("ISO 9660 Level & Extensions")
                        .font(DiscForgeFont.titleSmall())
                        .foregroundStyle(palette.onSurface)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Iso9660Level.allCases) { lvl in
                                DFChip(title: lvl.label, selected: state.fsConfig.isoLevel == lvl) {
                                    viewModel.updateFileSystemConfig { var c = $0; c.isoLevel = lvl; return c }
                                }
                            }
                        }
                    }
                    ToggleRow(title: "Joliet Unicode Extension (64 chars)", isOn: Binding(
                        get: { state.fsConfig.usesJoliet },
                        set: { v in viewModel.updateFileSystemConfig { var c = $0; c.includeJoliet = v; return c } }
                    ))
                    ToggleRow(title: "Rock Ridge POSIX Extension (SUSP/NM)", isOn: Binding(
                        get: { state.fsConfig.includeRockRidge },
                        set: { v in viewModel.updateFileSystemConfig { var c = $0; c.includeRockRidge = v; return c } }
                    ))
                }

                ToggleRow(title: "Include UDF Bridge / Volume", isOn: Binding(
                    get: { state.fsConfig.usesUdf },
                    set: { v in viewModel.updateFileSystemConfig { var c = $0; c.includeUdf = v; return c } }
                ))

                if state.fsConfig.usesUdf {
                    Text("UDF Revision")
                        .font(DiscForgeFont.titleSmall())
                        .foregroundStyle(palette.onSurface)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(UdfRevision.allCases) { rev in
                                DFChip(title: rev.label, selected: state.fsConfig.udfRevision == rev) {
                                    viewModel.updateFileSystemConfig { var c = $0; c.udfRevision = rev; return c }
                                }
                            }
                        }
                    }
                }

                if state.capacityConfig.sectorMode != .audio2352 {
                    Divider()
                    CopyProtectionCard(
                        enabled: state.fsConfig.copyProtectionEnabled,
                        outputFormat: state.fsConfig.outputFormat,
                        onToggle: { on in viewModel.updateFileSystemConfig { var c = $0; c.copyProtectionEnabled = on; return c } },
                        onSwitchToBinCue: { viewModel.updateFileSystemConfig { var c = $0; c.outputFormat = .binCue; return c } }
                    )
                }

                if state.activeTemplate?.supportsLegacyAutorunToggle == true {
                    Divider()
                    ToggleRow(
                        title: "Preserve Legacy Windows Autorun Files",
                        subtitle: "Includes AUTORUN.INF, VCD_PLAY.EXE, and desktop.ini from the VCD archive (never executed).",
                        isOn: Binding(
                            get: { state.preserveLegacyVcdFiles },
                            set: { viewModel.togglePreserveLegacyVcdFiles($0) }
                        )
                    )
                }
            }
            .padding(16)
        }
    }

    private var audioCard: some View {
        let m = state.audioCdMetadata
        return DFCard(fill: \.secondaryContainer, spacing: 6, padding: 14) {
            HStack {
                Text("Audio CD Disc Metadata & Subcodes")
                    .font(DiscForgeFont.titleMedium())
                    .foregroundStyle(palette.onSecondaryContainer)
                Spacer(minLength: 4)
                PillButton(title: "Edit Metadata", action: onAudioMeta)
            }
            Text("Album: \(m.albumTitle.isBlank ? state.projectName : m.albumTitle) • Performer: \(m.albumPerformer.isBlank ? "Various Artists" : m.albumPerformer)")
                .font(DiscForgeFont.bodySmall())
                .foregroundStyle(palette.onSecondaryContainer)
            Text("Genre: \(m.genre.isBlank ? "Audio CD" : m.genre) • Catalog: \(m.catalogMcn.isBlank ? "None" : m.catalogMcn) • DiscID: \(m.discId.isBlank ? "None" : m.discId)")
                .font(DiscForgeFont.labelSmall())
                .foregroundStyle(palette.onSecondaryContainer)
        }
    }
}

// MARK: - Tab 3: boot & output

private struct BootAndOutputTab: View {
    @Environment(\.palette) private var palette
    @ObservedObject var viewModel: DiscForgeViewModel
    let onPickBootImage: () -> Void
    let onPickSecondaryEfi: () -> Void
    let onLoadCue: () -> Void
    let onSaveCue: () -> Void
    let onOpenFloppy: () -> Void
    let onOpenCapacity: () -> Void

    private var state: DiscProjectUiState { viewModel.projectState }
    private var boot: BootConfig { state.bootConfig }

    private var isAudioCdMode: Bool {
        state.capacityConfig.sectorMode == .audio2352 || state.activeTemplate?.id == .audioCd
    }

    private var candidateBootFiles: [DiscFile] {
        var found: [DiscFile] = []
        func walk(_ folder: DiscFolder) {
            for entry in folder.children {
                switch entry {
                case .file(let f):
                    if ["IMG", "IMA", "IMZ", "BIF", "BIN", "EFI"].contains(f.fileExtension.uppercased()) { found.append(f) }
                case .folder(let sub):
                    walk(sub)
                }
            }
        }
        walk(state.rootFolder)
        return Array(found.prefix(3))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Output Container Format")
                    .font(DiscForgeFont.titleMedium())
                    .foregroundStyle(palette.onSurface)
                ForEach(OutputImageFormat.allCases) { fmt in
                    DFRadioRow(
                        title: fmt.label,
                        subtitle: fmt == .iso
                            ? "Single 2048 B/sector optical image for data CD/DVD/BD."
                            : "Raw 2352 B/sector image + CUE sheet for Audio CD (CD-DA 16-bit PCM) & VCD Mode 2 XA.",
                        selected: state.fsConfig.outputFormat == fmt,
                        selectedFill: \.primaryContainer,
                        idleFill: \.surfaceContainer
                    ) {
                        viewModel.updateFileSystemConfig { var c = $0; c.outputFormat = fmt; return c }
                    }
                }

                if state.capacityConfig.sectorMode != .audio2352 {
                    CopyProtectionCard(
                        enabled: state.fsConfig.copyProtectionEnabled,
                        outputFormat: state.fsConfig.outputFormat,
                        onToggle: { on in viewModel.updateFileSystemConfig { var c = $0; c.copyProtectionEnabled = on; return c } },
                        onSwitchToBinCue: { viewModel.updateFileSystemConfig { var c = $0; c.outputFormat = .binCue; return c } }
                    )
                }

                if state.fsConfig.outputFormat == .binCue {
                    binCueSection
                }

                Divider()
                if isAudioCdMode {
                    DFCard(fill: \.surfaceContainerLow, spacing: 8, padding: 14) {
                        HStack(spacing: 10) {
                            Image(systemName: "music.note").foregroundStyle(palette.primary)
                            Text("Audio CD (Red Book CD-DA) outputs 16-bit 44.1 kHz PCM tracks as .BIN + .CUE. El Torito bootable disc options are disabled for Audio CDs.")
                                .font(DiscForgeFont.bodySmall())
                                .foregroundStyle(palette.onSurfaceVariant)
                        }
                    }
                } else {
                    bootSection
                }

                Divider()
                Button(action: onOpenCapacity) {
                    HStack {
                        Image(systemName: "slider.horizontal.3")
                        Text("Configure Disc Capacity & Padding (\(state.capacityConfig.mediaPreset.displayName))")
                            .font(DiscForgeFont.labelLarge())
                            .multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .foregroundStyle(palette.primary)
                    .overlay(Capsule().stroke(palette.outline, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
            .padding(16)
        }
    }

    private var binCueSection: some View {
        let cueIssues: [String] = state.cueSheetText.isBlank ? [] : AudioCdEngine.validateCueSheet(cueText: state.cueSheetText)
        let ok = cueIssues.isEmpty
        return VStack(alignment: .leading, spacing: 12) {
            Text("BIN/CUE Track Mode")
                .font(DiscForgeFont.titleSmall())
                .foregroundStyle(palette.onSurface)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(SectorMode.allCases) { mode in
                        DFChip(title: mode.label, selected: state.capacityConfig.sectorMode == mode) {
                            viewModel.updateCapacityConfig { var c = $0; c.sectorMode = mode; return c }
                        }
                    }
                }
            }
            DFCard(fill: \.surfaceContainerHigh, spacing: 10, padding: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(".CUE Sheet Editor")
                            .font(DiscForgeFont.titleMedium())
                            .foregroundStyle(palette.onSurface)
                        Text(ok ? "Syntax valid • Ready for .BIN+.CUE export"
                                : "\(cueIssues.count) issue(s): \(cueIssues.first ?? "")")
                            .font(DiscForgeFont.labelSmall())
                            .foregroundStyle(ok ? palette.success : palette.warning)
                    }
                    Spacer()
                    Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(ok ? palette.success : palette.warning)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        PillButton(title: "Sync Tracks", systemImage: "arrow.triangle.2.circlepath", prominent: true) {
                            viewModel.regenerateCueSheetFromTracks()
                        }
                        PillButton(title: "Load .CUE", systemImage: "doc", action: onLoadCue)
                        PillButton(title: "Save .CUE", systemImage: "square.and.arrow.down", action: onSaveCue)
                    }
                }
                Text("CUE Sheet Script (.cue)")
                    .font(DiscForgeFont.labelMedium())
                    .foregroundStyle(palette.onSurfaceVariant)
                TextEditor(text: Binding(
                    get: { state.cueSheetText },
                    set: { viewModel.updateCueSheetText($0) }
                ))
                .font(DiscForgeFont.mono(12))
                .dfHideScrollContentBackground()
                .textInputAutocapitalization(.never)
                .dfAutocorrectionDisabled()
                .frame(minHeight: 140, maxHeight: 300)
                .padding(8)
                .background(palette.surfaceVariant, in: RoundedRectangle(cornerRadius: DiscForgeRadius.small, style: .continuous))
            }
        }
    }

    private var bootSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            ToggleRow(
                title: "El Torito Bootable Disc",
                subtitle: "Generates a Boot Record Volume Descriptor and Validation Boot Catalog (requires ISO 9660).",
                isOn: Binding(
                    get: { boot.enabled },
                    set: { v in viewModel.updateBootConfig { var b = $0; b.enabled = v; return b } }
                ),
                enabled: state.fsConfig.usesIso9660
            )

            if boot.enabled && state.fsConfig.usesIso9660 {
                DFSecondaryButton(
                    title: boot.bootImageSource != nil
                        ? "Boot Image: \(boot.bootImageName) (\(CapacityCalculator.formatBytes(bytes: boot.bootImageSize)))"
                        : "Select Boot Image (.img / .ima / .imz / .bin / .bif / .efi)",
                    systemImage: "square.and.arrow.up",
                    action: onPickBootImage
                )

                if boot.bootImageSource == nil {
                    TintedCard(tint: palette.warning) {
                        Text("No boot image attached yet. VMs (MS-DOS, Windows 9x/ME, Linux) require an El Torito floppy (.img/.ima/.imz) or bootloader (.bin/.bif) to boot.")
                            .font(DiscForgeFont.bodySmall())
                            .foregroundStyle(palette.onSurface)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                PillButton(title: "Open Floppy Creator", systemImage: "opticaldisc", prominent: true, action: onOpenFloppy)
                                ForEach(candidateBootFiles) { cand in
                                    PillButton(title: "Use \(cand.name)") {
                                        viewModel.attachWorkspaceFileAsBoot(cand)
                                    }
                                }
                            }
                        }
                    }
                }

                Text("Boot Platform").font(DiscForgeFont.titleSmall()).foregroundStyle(palette.onSurface)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(BootPlatform.allCases) { platform in
                            DFChip(title: platform.label, selected: boot.platform == platform) {
                                viewModel.updateBootConfig { var b = $0; b.platform = platform; return b }
                            }
                        }
                    }
                }

                Text("Emulation Mode").font(DiscForgeFont.titleSmall()).foregroundStyle(palette.onSurface)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(BootEmulationType.allCases) { emu in
                            DFChip(title: emu.label, selected: boot.emulationType == emu) {
                                viewModel.updateBootConfig { var b = $0; b.emulationType = emu; return b }
                            }
                        }
                    }
                }

                if boot.emulationType == .noEmulation && boot.platform == .x86Bios {
                    ToggleRow(
                        title: "Patch Boot Info Table",
                        subtitle: "Required for ISOLINUX, SYSLINUX & GRUB2 (cdboot/eltorito.img).",
                        isOn: Binding(
                            get: { boot.patchBootInfoTable },
                            set: { v in viewModel.updateBootConfig { var b = $0; b.patchBootInfoTable = v; return b } }
                        )
                    )
                }

                if boot.emulationType == .noEmulation {
                    BootLoadFields(
                        sectorsToLoad: boot.sectorsToLoad,
                        loadSegment: boot.loadSegment,
                        onSectors: { v in viewModel.updateBootConfig { var b = $0; b.sectorsToLoad = v; return b } },
                        onSegment: { v in viewModel.updateBootConfig { var b = $0; b.loadSegment = v; return b } }
                    )
                } else {
                    let seg = String(boot.loadSegment, radix: 16, uppercase: true).padStart(4, "0")
                    Text("El Torito \(boot.emulationType.label): Initial boot load = 1 sector (512 B) to 0x\(seg); BIOS INT 13h serves remaining disk sectors.")
                        .font(DiscForgeFont.labelSmall())
                        .foregroundStyle(palette.onSecondaryContainer)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.secondaryContainer, in: RoundedRectangle(cornerRadius: DiscForgeRadius.small, style: .continuous))
                }

                if boot.platform == .x86Bios {
                    Divider()
                    Text("Dual BIOS + UEFI Boot (Optional)")
                        .font(DiscForgeFont.titleSmall())
                        .foregroundStyle(palette.onSurface)
                    HStack(spacing: 8) {
                        DFSecondaryButton(
                            title: boot.secondaryEfiSource != nil
                                ? "UEFI: \(boot.secondaryEfiName) (\(CapacityCalculator.formatBytes(bytes: boot.secondaryEfiSize)))"
                                : "Add Secondary UEFI Boot Image (efisys.bin)",
                            systemImage: "square.and.arrow.up",
                            action: onPickSecondaryEfi
                        )
                        if boot.secondaryEfiSource != nil {
                            Button { viewModel.clearSecondaryEfiBootImage() } label: {
                                Image(systemName: "xmark.circle")
                                    .frame(width: 40, height: 40)
                                    .foregroundStyle(palette.primary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove UEFI boot image")
                        }
                    }
                }
            }
        }
    }
}

private struct BootLoadFields: View {
    let sectorsToLoad: Int
    let loadSegment: Int
    let onSectors: (Int) -> Void
    let onSegment: (Int) -> Void

    @State private var sectorsInput: String
    @State private var segInput: String

    init(sectorsToLoad: Int, loadSegment: Int, onSectors: @escaping (Int) -> Void, onSegment: @escaping (Int) -> Void) {
        self.sectorsToLoad = sectorsToLoad
        self.loadSegment = loadSegment
        self.onSectors = onSectors
        self.onSegment = onSegment
        _sectorsInput = State(initialValue: String(sectorsToLoad))
        _segInput = State(initialValue: String(loadSegment, radix: 16, uppercase: true).padStart(4, "0"))
    }

    var body: some View {
        HStack(spacing: 8) {
            DFTextField(title: "Sectors to Load (512B)", text: Binding(
                get: { sectorsInput },
                set: { raw in
                    let filtered = String(raw.filter { $0.isASCII && $0.isNumber }.prefix(5))
                    sectorsInput = filtered
                    if let v = Int(filtered), v >= 1, v <= 65535 { onSectors(v) }
                }
            ), keyboard: .numberPad, monospaced: true)
            DFTextField(title: "Load Segment (Hex)", text: Binding(
                get: { segInput },
                set: { raw in
                    let filtered = String(raw.uppercased().filter { $0.isASCII && $0.isHexDigit }.prefix(4))
                    segInput = filtered
                    if let v = Int(filtered, radix: 16) { onSegment(v) }
                }
            ), monospaced: true, autocapitalization: .characters)
        }
    }
}

// MARK: - Sheets

private struct MoveSheet: View {
    @Environment(\.palette) private var palette
    let root: DiscFolder
    let entry: DiscEntry
    let onChoose: (String) -> Void
    let onClose: () -> Void

    var body: some View {
        DFNavigationContainer {
            List {
                ForEach(Array(DiscTreeManager.getAllFolders(root: root).filter { $0.first.id != entry.id }.enumerated()), id: \.offset) { _, item in
                    Button {
                        onChoose(item.first.id)
                    } label: {
                        Label(item.second, systemImage: "folder")
                            .foregroundStyle(palette.onSurface)
                    }
                }
            }
            .navigationTitle("Move '\(entry.name)' to...")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", action: onClose) }
            }
        }
        .dfPresentationDetents(.mediumAndLarge)
    }
}

private struct EntryInfoSheet: View {
    @Environment(\.palette) private var palette
    let entry: DiscEntry
    let onClose: () -> Void

    var body: some View {
        DFNavigationContainer {
            VStack(alignment: .leading, spacing: 8) {
                switch entry {
                case .folder(let folder):
                    let size = DiscTreeManager.computeFolderSize(folder: folder)
                    row("Type: Folder")
                    row("Size: \(CapacityCalculator.formatBytes(bytes: size)) (\(size) bytes)")
                    row("Items: \(folder.children.count)")
                case .file(let file):
                    let size = file.source.sizeBytes
                    row("Type: \(file.fileExtension.isBlank ? "BIN" : file.fileExtension) File")
                    row("Size: \(CapacityCalculator.formatBytes(bytes: size)) (\(size) bytes)")
                }
                Spacer()
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.background)
            .navigationTitle(entry.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("OK", action: onClose) }
            }
        }
        .dfPresentationDetents(.medium)
    }

    private func row(_ text: String) -> some View {
        Text(text).font(DiscForgeFont.bodyMedium()).foregroundStyle(palette.onSurface)
    }
}

private struct AudioCdDiscMetadataSheet: View {
    @Environment(\.palette) private var palette
    let suggestedDiscId: String
    let onSave: (AudioCdDiscMetadata) -> Void
    let onCancel: () -> Void

    @State private var draft: AudioCdDiscMetadata

    init(initial: AudioCdDiscMetadata, suggestedDiscId: String = "", onSave: @escaping (AudioCdDiscMetadata) -> Void, onCancel: @escaping () -> Void) {
        _draft = State(initialValue: initial)
        self.suggestedDiscId = suggestedDiscId
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        DFNavigationContainer {
            ScrollView {
                VStack(spacing: 10) {
                    DFTextField(title: "Album Title (TITLE)", text: $draft.albumTitle, autocapitalization: .words)
                    DFTextField(title: "Album Performer / Artist (PERFORMER)", text: $draft.albumPerformer, autocapitalization: .words)
                    DFTextField(title: "Songwriter (SONGWRITER)", text: $draft.songwriter, autocapitalization: .words)
                    DFTextField(title: "Composer (REM COMPOSER)", text: $draft.composer, autocapitalization: .words)
                    DFTextField(title: "Arranger (REM ARRANGER)", text: $draft.arranger, autocapitalization: .words)
                    HStack(spacing: 8) {
                        DFTextField(title: "Genre", text: $draft.genre, autocapitalization: .words)
                        DFTextField(title: "Year / Date", text: $draft.date)
                    }
                    DFTextField(title: "Media Catalog Number / UPC (13 digits)", text: Binding(
                        get: { draft.catalogMcn },
                        set: { draft.catalogMcn = String($0.filter { $0.isASCII && $0.isNumber }.prefix(13)) }
                    ), keyboard: .numberPad, monospaced: true)
                    HStack(spacing: 8) {
                        DFTextField(title: "CDDB Disc ID (REM DISCID)", text: Binding(
                            get: { draft.discId },
                            set: { draft.discId = String($0.uppercased().prefix(8)) }
                        ), monospaced: true, autocapitalization: .characters)
                        if !suggestedDiscId.isEmpty {
                            PillButton(title: "Auto ID") { draft.discId = suggestedDiscId }
                        }
                    }
                    DFTextField(title: "REM COMMENT", text: $draft.comment)
                    DFTextField(title: "Message / Notes (REM MESSAGE)", text: $draft.message)
                }
                .padding(16)
            }
            .background(palette.background)
            .navigationTitle("Audio CD Metadata & Subcodes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onCancel) }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { onSave(draft) } }
            }
        }
        .dfPresentationDetents(.large)
    }
}

private struct AudioTrackMetadataSheet: View {
    @Environment(\.palette) private var palette
    let trackFilename: String
    let onSave: (AudioTrackMetadata) -> Void
    let onCancel: () -> Void

    @State private var draft: AudioTrackMetadata
    @State private var index00Text: String

    init(trackFilename: String, initial: AudioTrackMetadata, onSave: @escaping (AudioTrackMetadata) -> Void, onCancel: @escaping () -> Void) {
        self.trackFilename = trackFilename
        self.onSave = onSave
        self.onCancel = onCancel
        _draft = State(initialValue: initial)
        _index00Text = State(initialValue: String(initial.index00PauseFrames))
    }

    var body: some View {
        DFNavigationContainer {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(trackFilename)
                        .font(DiscForgeFont.labelMedium())
                        .foregroundStyle(palette.primary)
                    DFTextField(title: "Track Title (CD-Text TITLE)", text: $draft.title, autocapitalization: .words)
                    DFTextField(title: "Track Performer (PERFORMER)", text: $draft.performer, autocapitalization: .words)
                    DFTextField(title: "Track Songwriter (SONGWRITER)", text: $draft.songwriter, autocapitalization: .words)
                    DFTextField(title: "ISRC (12 chars, e.g. USRC17607839)", text: Binding(
                        get: { draft.isrc },
                        set: { draft.isrc = String($0.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(12)) }
                    ), monospaced: true, autocapitalization: .characters)
                    Text("Subcode FLAGS (Q-Channel)")
                        .font(DiscForgeFont.labelLarge())
                        .foregroundStyle(palette.onSurface)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(CueSubcodeFlag.allCases) { flag in
                                let selected = draft.flags.contains(flag)
                                DFChip(title: flag.code, selected: selected) {
                                    if selected { draft.flags.remove(flag) } else { draft.flags.insert(flag) }
                                }
                            }
                        }
                    }
                    HStack(spacing: 8) {
                        DFTextField(title: "PREGAP (MM:SS:FF)", text: $draft.pregapMsf, placeholder: "00:02:00", monospaced: true)
                        DFTextField(title: "POSTGAP (MM:SS:FF)", text: $draft.postgapMsf, placeholder: "00:02:00", monospaced: true)
                    }
                    DFTextField(title: "INDEX 00 Pre-gap Pause (CD Frames, 75 = 1s)", text: Binding(
                        get: { index00Text },
                        set: { index00Text = String($0.filter { $0.isASCII && $0.isNumber }.prefix(4)) }
                    ), keyboard: .numberPad, monospaced: true)
                }
                .padding(16)
            }
            .background(palette.background)
            .navigationTitle("Track Subcodes & Metadata")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onCancel) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        var result = draft
                        result.index00PauseFrames = Int(index00Text) ?? 0
                        onSave(result)
                    }
                }
            }
        }
        .dfPresentationDetents(.large)
    }
}


// MARK: - Compression ratio card

private struct AuthorCompressionRatioCard: View {
    @Environment(\.palette) private var palette
    let estimate: DiscCompressionEstimate
    let onSetManualRatio: (Int?) -> Void
    @State private var manualInputText = ""

    private var syncKey: String { "\(estimate.isManualOverride)-\(estimate.manualRatioPercent ?? -1)" }

    private var roundedRatio: Int { min(max(Int(estimate.compressionRatioPercent.rounded()), 1), 100) }

    private var activePercent: Int {
        let base = estimate.manualRatioPercent ?? (estimate.originalBytes > 0 ? roundedRatio : 70)
        return min(max(base, 1), 100)
    }

    private func whole(_ v: Double) -> String { String(format: "%.0f", v) }

    private var badgeText: String {
        if estimate.isManualOverride {
            return "\(estimate.manualRatioPercent ?? roundedRatio)% (Manual)"
        } else if estimate.originalBytes > 0 {
            return "\(whole(estimate.compressionRatioPercent))% (\(whole(estimate.spaceSavingsPercent))% saved)"
        }
        return "Auto (Add files)"
    }

    private var note: String {
        if estimate.isManualOverride {
            let pct = estimate.manualRatioPercent ?? roundedRatio
            if estimate.originalBytes > 0 {
                return "Manual compression ratio set to \(pct)% (\(whole(estimate.spaceSavingsPercent))% target size reduction applied to payload.)"
            }
            return "Manual compression ratio set to \(pct)% (\(max(100 - pct, 0))% reduction — add files to apply to disc payload.)"
        }
        if estimate.originalBytes == 0 {
            return "Depends heavily on what is inside the disc image rather than the .ISO format itself — add files to estimate."
        }
        if estimate.spaceSavingsPercent >= 45 {
            return "High compressibility — payload is mostly text, scripts, executables, disk images, or uncompressed PCM."
        }
        if estimate.spaceSavingsPercent >= 15 {
            return "Mixed payload — contains both compressible data and pre-compressed media/archives."
        }
        return "Low compressibility — payload is mostly pre-compressed video, audio, images, or ZIP/7z archives (near 1:1 inside .ISO)."
    }

    var body: some View {
        DFCard(fill: \.surfaceContainerLow, spacing: 8, padding: 14) {
            HStack {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .foregroundStyle(palette.primary)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Compression Ratio")
                            .font(DiscForgeFont.titleSmall())
                            .foregroundStyle(palette.onSurface)
                        Text(estimate.isManualOverride ? "Manual Target Override" : "Auto (Content-Based)")
                            .font(DiscForgeFont.labelSmall())
                            .foregroundStyle(palette.onSurfaceVariant)
                    }
                }
                Spacer(minLength: 4)
                Text(badgeText)
                    .font(DiscForgeFont.labelMedium())
                    .foregroundStyle(estimate.isManualOverride ? palette.onTertiaryContainer : palette.onPrimaryContainer)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        estimate.isManualOverride ? palette.tertiaryContainer : palette.primaryContainer,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    DFChip(title: "Auto", selected: !estimate.isManualOverride) { onSetManualRatio(nil) }
                    ForEach([15, 35, 50, 75, 95], id: \.self) { pct in
                        DFChip(title: "\(pct)%", selected: estimate.isManualOverride && estimate.manualRatioPercent == pct) {
                            onSetManualRatio(pct)
                        }
                    }
                }
            }

            HStack(spacing: 10) {
                Slider(
                    value: Binding(
                        get: { Double(activePercent) },
                        set: { v in
                            let rounded = min(max(Int(v.rounded()), 1), 100)
                            manualInputText = String(rounded)
                            onSetManualRatio(rounded)
                        }
                    ),
                    in: 1...100
                )
                HStack(spacing: 2) {
                    TextField("Ratio %", text: Binding(
                        get: { manualInputText },
                        set: { raw in
                            let digits = String(raw.filter { $0.isASCII && $0.isNumber }.prefix(3))
                            manualInputText = digits
                            if let pct = Int(digits), (1...100).contains(pct) { onSetManualRatio(pct) }
                        }
                    ))
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .font(DiscForgeFont.bodyMedium())
                    .frame(width: 52)
                    Text("%").font(DiscForgeFont.bodyMedium()).foregroundStyle(palette.onSurfaceVariant)
                }
                .padding(.horizontal, 8)
                .frame(height: 40)
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(palette.outline, lineWidth: 1))
            }

            if estimate.originalBytes > 0 {
                ProgressView(value: min(max(estimate.compressionRatioPercent / 100.0, 0), 1))
                    .tint(estimate.spaceSavingsPercent >= 35 ? palette.success : palette.primary)
                HStack {
                    Text("Payload: \(CapacityCalculator.formatBytes(bytes: estimate.originalBytes))")
                        .font(DiscForgeFont.labelSmall())
                        .foregroundStyle(palette.onSurfaceVariant)
                    Spacer(minLength: 4)
                    Text("Est. Archive (.zip/.7z): \(CapacityCalculator.formatBytes(bytes: estimate.estimatedCompressedBytes))")
                        .font(DiscForgeFont.labelSmall())
                        .foregroundStyle(palette.primary)
                }
                HStack {
                    Text("Compressible: \(CapacityCalculator.formatBytes(bytes: estimate.compressibleBytes))")
                        .font(DiscForgeFont.labelSmall())
                        .foregroundStyle(palette.success)
                    Spacer(minLength: 4)
                    Text("Pre-compressed: \(CapacityCalculator.formatBytes(bytes: estimate.incompressibleBytes))")
                        .font(DiscForgeFont.labelSmall())
                        .foregroundStyle(palette.onSurfaceVariant)
                }
            }

            Text(note)
                .font(DiscForgeFont.bodySmall())
                .foregroundStyle(palette.onSurfaceVariant)
            Text("Note: Compression ratio depends heavily on what files are inside the disc image rather than the .ISO format itself.")
                .font(DiscForgeFont.labelSmall())
                .foregroundStyle(palette.onSurfaceVariant)
        }
        .dfOnChangeInitial(of: syncKey) { _ in
            manualInputText = String(estimate.manualRatioPercent ?? roundedRatio)
        }
    }
}

// MARK: - Copy protection card

private struct CopyProtectionCard: View {
    @Environment(\.palette) private var palette
    let enabled: Bool
    let outputFormat: OutputImageFormat
    let onToggle: (Bool) -> Void
    let onSwitchToBinCue: () -> Void

    var body: some View {
        DFCard(fill: \.surfaceContainerLow, spacing: 8, padding: 14) {
            HStack {
                HStack(spacing: 8) {
                    Image(systemName: enabled ? "lock.fill" : "lock.open")
                        .foregroundStyle(enabled ? palette.tertiary : palette.onSurfaceVariant)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Copy Protection (\(enabled ? "On" : "Off"))")
                            .font(DiscForgeFont.titleSmall())
                            .foregroundStyle(palette.onSurface)
                        Text(enabled
                             ? "ECMA-119 PVD Copyright Marker & Protection Flag Active"
                             : "Standard unprotected optical data sectors")
                            .font(DiscForgeFont.labelSmall())
                            .foregroundStyle(palette.onSurfaceVariant)
                    }
                }
                Spacer(minLength: 4)
                Toggle("", isOn: Binding(get: { enabled }, set: onToggle)).labelsHidden()
            }
            Text("Optical discs (CD, DVD, or console discs) can include anti-copying mechanisms in their data structure, file layout, or encryption. Standard .ISO files only capture plain 2048-byte data sectors, so they often fail to preserve physical/low-level protections without raw formats like BIN/CUE or MDF/MDS.")
                .font(DiscForgeFont.bodySmall())
                .foregroundStyle(palette.onSurfaceVariant)
            if enabled {
                let isIso = outputFormat == .iso
                VStack(alignment: .leading, spacing: 6) {
                    Text(isIso
                         ? "Plain .ISO mode: DiscForge will stamp the ECMA-119 PVD Copyright/Protection identifier (COPY_PROTECTED_MEDIA;1), but 2048-byte .ISO sectors cannot hold raw subchannel or EDC/ECC protection rings."
                         : "Raw BIN/CUE (2352 B/sector) active: Sync headers, EDC fields, PVD protection identifier, and CUE protection remarks (REM COPY_PROTECTION ON) will be written.")
                        .font(DiscForgeFont.labelSmall())
                        .foregroundStyle(palette.onSurface)
                    if isIso {
                        PillButton(title: "Switch to BIN/CUE (2352 B/sector)", action: onSwitchToBinCue)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    (isIso ? palette.warning.opacity(0.16) : palette.success.opacity(0.14)),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
            }
        }
    }
}
