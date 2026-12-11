import SwiftUI
import UniformTypeIdentifiers
import UIKit

// MARK: - ISO / UDF Explorer

/// What the user asked to export; kept while the destination dialog is on screen.
private enum ExplorerExport {
    case file(InspectedDiscEntry)
    case folder(String)
    case all
    case selected(Set<String>)
    case zip(prefix: String?, selected: Set<String>?)
    case track(InspectedAudioTrack)
    case rip(includeM3u: Bool, asZip: Bool, selected: Set<Int>?)
}

private enum ExplorerPicker {
    case image
    case cue
    case bin
    case bins
    case binFolder
}

/// Folder hierarchy pre-indexed once per opened image so navigation stays instant.
private struct ExplorerIndex {
    var key = ""
    var byParent: [String: [InspectedDiscEntry]] = [:]
    var allSorted: [InspectedDiscEntry] = []

    static func build(key: String, entries: [InspectedDiscEntry]) -> ExplorerIndex {
        func ordered(_ a: InspectedDiscEntry, _ b: InspectedDiscEntry) -> Bool {
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            return a.name.lowercased() < b.name.lowercased()
        }
        var byParent = [String: [InspectedDiscEntry]]()
        for entry in entries {
            let parent = entry.path.substringBeforeLast("/", missingDelimiterValue: "")
            byParent[parent, default: []].append(entry)
        }
        for (k, list) in byParent {
            byParent[k] = list.sorted(by: ordered)
        }
        return ExplorerIndex(key: key, byParent: byParent, allSorted: entries.sorted(by: ordered))
    }
}

struct IsoExplorerScreen: View {
    @Environment(\.palette) private var palette
    @ObservedObject var viewModel: DiscForgeViewModel
    var onEditInWorkspace: () -> Void = {}
    var onInspectProperties: () -> Void = {}

    @State private var currentPath = ""
    @State private var searchQuery = ""
    @State private var selectedRipFormat: AudioRipFormat = .wav
    @State private var includeM3uPlaylist = true
    @State private var compressAsZip = true
    @State private var trackSelectionMode = false
    @State private var selectedTrackNumbers = Set<Int>()
    @State private var entrySelectionMode = false
    @State private var selectedEntryPaths = Set<String>()
    @State private var showCueSheet = false
    @State private var expandedBinFileIndices = Set<Int>()
    @State private var activePicker: ExplorerPicker = .image
    @State private var showPicker = false
    @State private var locateTarget: (index: Int, name: String)? = nil
    @State private var pendingExport: ExplorerExport?
    @State private var showDestination = false
    @State private var index = ExplorerIndex()

    private var inspected: ImageInspectionResult? { viewModel.inspectedImage }

    private var indexKey: String {
        guard let i = inspected else { return "" }
        return "\(i.uriString)|\(i.filename)|\(i.entries.count)"
    }

    private var visibleEntries: [InspectedDiscEntry] {
        guard inspected != nil, index.key == indexKey else { return [] }
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            return index.allSorted.filter { $0.name.localizedCaseInsensitiveContains(q) }
        }
        return index.byParent[currentPath] ?? []
    }

    private var pickerTypes: [UTType] {
        activePicker == .binFolder ? [.folder] : [.item]
    }

    private var pickerAllowsMultiple: Bool {
        activePicker == .bins
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                header
                if viewModel.isInspecting {
                    ProgressView().frame(maxWidth: .infinity)
                }
                if let task = viewModel.explorerTaskProgress {
                    taskProgressCard(task)
                } else if let msg = viewModel.extractionProgress {
                    DFCard(fill: \.secondaryContainer, spacing: 8, padding: 12) {
                        HStack {
                            Text(msg)
                                .font(DiscForgeFont.bodySmall())
                                .foregroundStyle(palette.onSecondaryContainer)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button("Dismiss") { viewModel.clearExtractionMessage() }
                                .font(DiscForgeFont.labelLarge())
                        }
                    }
                }
                if let inspected = inspected {
                    summaryCard(inspected)
                    if inspected.hasCopyProtection {
                        copyProtectionCard(inspected)
                    }
                    if !inspected.cueFileTracks.isEmpty {
                        cueBinMappingCard(inspected)
                    }
                    if inspected.isAudioCd {
                        audioSection(inspected)
                    }
                    if !inspected.isAudioCd || !inspected.entries.isEmpty {
                        searchBar
                        if entrySelectionMode || !selectedEntryPaths.isEmpty {
                            selectionBar
                        }
                        ForEach(visibleEntries) { entry in
                            entryRow(entry)
                        }
                    }
                } else {
                    emptyCard
                }
            }
            .padding(16)
        }
        .background(palette.background)
        .dfOnChangeInitial(of: indexKey) { newKey in
            if let i = inspected, index.key != newKey {
                index = ExplorerIndex.build(key: newKey, entries: i.entries)
            }
        }
        .onChange(of: inspected?.filename) { _ in
            resetLocalState()
        }
        .onChange(of: inspected?.cueSheetSource) { _ in
            expandedBinFileIndices = []
        }
        .exportDestinationDialog(isPresented: $showDestination) { folder in
            performExport(folder: folder)
        }
        .background(
            Color.clear.fileImporter(
                isPresented: $showPicker,
                allowedContentTypes: pickerTypes,
                allowsMultipleSelection: pickerAllowsMultiple
            ) { result in
                handlePicked(result)
            }
        )
        .sheet(isPresented: $showCueSheet) {
            cueSheetViewer
        }
    }

    // MARK: Actions

    private func resetLocalState() {
        currentPath = ""
        searchQuery = ""
        trackSelectionMode = false
        selectedTrackNumbers = []
        entrySelectionMode = false
        selectedEntryPaths = []
        expandedBinFileIndices = []
        showCueSheet = false
    }

    private func clearExplorerAndResetLocalState() {
        resetLocalState()
        viewModel.clearExplorerImage()
    }

    private func openPicker(_ kind: ExplorerPicker) {
        activePicker = kind
        showPicker = true
    }

    private func handlePicked(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let first = urls.first else { return }
        switch activePicker {
        case .image:
            viewModel.openAndInspectIso(first)
        case .cue:
            viewModel.openCueSheetForExplorer(first)
        case .bin:
            if let target = locateTarget {
                viewModel.locateAudioBinsForExplorer([first], targetFileIndex: target.index, targetExpectedFilename: target.name)
            } else {
                viewModel.locateAudioBinForExplorer(first)
            }
            locateTarget = nil
        case .bins:
            viewModel.locateAudioBinsForExplorer(urls)
        case .binFolder:
            viewModel.locateAudioBinsFromFolder(first)
        }
    }

    private func request(_ export: ExplorerExport) {
        pendingExport = export
        showDestination = true
    }

    private var zipBaseName: String {
        let name = inspected?.filename ?? "disc"
        let base = name.substringBeforeLast(".", missingDelimiterValue: name)
        return base.isBlank ? "disc" : base
    }

    private func performExport(folder: URL?) {
        guard let export = pendingExport else { return }
        pendingExport = nil
        switch export {
        case .file(let entry):
            viewModel.extractSingleFile(entry, folder: folder)
        case .folder(let path):
            viewModel.extractAllToFolder(folder, folderPrefix: path)
        case .all:
            viewModel.extractAllToFolder(folder, folderPrefix: nil)
        case .selected(let paths):
            viewModel.extractAllToFolder(folder, folderPrefix: nil, selectedPaths: paths)
        case .zip(let prefix, let selected):
            let base = prefix.map { $0.substringAfterLast("/") } ?? zipBaseName
            viewModel.extractEntriesToZip(
                folder: folder,
                zipName: "\(base.isBlank ? zipBaseName : base).zip",
                folderPrefix: prefix,
                selectedPaths: selected
            )
        case .track(let track):
            viewModel.ripSingleAudioTrack(track, format: selectedRipFormat, folder: folder)
        case .rip(let includeM3u, let asZip, let selected):
            if asZip {
                let album = inspected?.volumeLabel ?? ""
                let base = album.isBlank ? zipBaseName : album
                viewModel.ripAudioTracksToZip(
                    selectedRipFormat,
                    folder: folder,
                    zipName: "\(base).zip",
                    createM3uPlaylist: includeM3u,
                    selectedTrackNumbers: selected
                )
            } else {
                viewModel.ripAllAudioTracksToFolder(
                    selectedRipFormat,
                    folder: folder,
                    createM3uPlaylist: includeM3u,
                    selectedTrackNumbers: selected
                )
            }
        }
    }

    private func goUp() {
        currentPath = currentPath.substringBeforeLast("/", missingDelimiterValue: "")
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("ISO / UDF Explorer")
                    .font(DiscForgeFont.headlineSmall())
                    .foregroundStyle(palette.onSurface)
                    .lineLimit(1)
                Text(inspected?.filename ?? "Open an .iso, .bin, or .cue disc image to browse & extract")
                    .font(DiscForgeFont.bodySmall())
                    .foregroundStyle(palette.onSurfaceVariant)
                    .lineLimit(2)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if inspected != nil || viewModel.explorerStatus != nil {
                        chipButton("Clear", systemImage: "xmark", prominent: false) { clearExplorerAndResetLocalState() }
                    }
                    chipButton("Open .CUE", systemImage: "music.note.list", prominent: false) { openPicker(.cue) }
                    chipButton("Open Image", systemImage: "folder", prominent: true) { openPicker(.image) }
                }
            }
        }
    }

    private var emptyCard: some View {
        DFCard(fill: \.surfaceContainerLow, spacing: 10, padding: 24) {
            VStack(spacing: 10) {
                Image(systemName: "opticaldisc")
                    .font(.system(size: 48))
                    .foregroundStyle(palette.primary)
                Text("No Disc Image Loaded")
                    .font(DiscForgeFont.titleMedium())
                    .foregroundStyle(palette.onSurface)
                Text("Tap Open Image to inspect ISO 9660, Joliet, Rock Ridge, UDF, El Torito, or BIN images directly from the Files app.")
                    .font(DiscForgeFont.bodySmall())
                    .foregroundStyle(palette.onSurfaceVariant)
                    .multilineTextAlignment(.center)
                if let status = viewModel.explorerStatus {
                    Text(status)
                        .font(DiscForgeFont.bodySmall())
                        .foregroundStyle(palette.error)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: Task progress

    private func taskProgressCard(_ task: ExplorerTaskProgress) -> some View {
        let fill: Color
        if task.isCompleted {
            fill = palette.success.opacity(0.14)
        } else if task.isError {
            fill = palette.error.opacity(0.14)
        } else if task.isRunning {
            fill = palette.primaryContainer
        } else {
            fill = palette.secondaryContainer
        }
        var stats = [String]()
        if task.totalItems > 0 { stats.append("\(task.completedItems)/\(task.totalItems) item(s)") }
        if task.totalBytes > 0 {
            stats.append("\(CapacityCalculator.formatBytes(bytes: task.bytesProcessed)) / \(CapacityCalculator.formatBytes(bytes: task.totalBytes))")
        }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(task.title)
                    .font(DiscForgeFont.titleSmall())
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text("\(task.percent)%")
                    .font(DiscForgeFont.labelLarge())
                    .fontWeight(.bold)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(palette.surface.opacity(0.72), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            ProgressView(value: task.fraction)
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(task.detail)
                        .font(DiscForgeFont.bodySmall())
                        .lineLimit(2)
                    if !stats.isEmpty {
                        DFCaption(text: stats.joined(separator: " • "), mono: true)
                    }
                }
                Spacer(minLength: 8)
                if task.isRunning {
                    Button("Cancel") { viewModel.cancelExplorerTask() }
                        .buttonStyle(.bordered)
                        .frame(minHeight: 44)
                } else {
                    Button("Dismiss") { viewModel.clearExtractionMessage() }
                        .buttonStyle(.borderless)
                        .frame(minHeight: 44)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(fill, in: RoundedRectangle(cornerRadius: DiscForgeRadius.medium, style: .continuous))
    }

    // MARK: Summary

    private func summaryCard(_ inspected: ImageInspectionResult) -> some View {
        DFCard(spacing: 8, padding: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(inspected.volumeLabel)
                        .font(DiscForgeFont.titleMedium())
                        .foregroundStyle(palette.onSurface)
                    Text("\(inspected.filesystemSummary) • \(inspected.fileCount) files, \(inspected.directoryCount) folders")
                        .font(DiscForgeFont.labelSmall())
                        .foregroundStyle(palette.primary)
                }
                Spacer()
                Image(systemName: inspected.integrity.isValid ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(inspected.integrity.isValid ? palette.success : palette.warning)
                    .accessibilityLabel(inspected.integrity.summary)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    summaryButtons(inspected)
                }
            }
            if let status = viewModel.explorerStatus {
                Text(status)
                    .font(DiscForgeFont.bodySmall())
                    .foregroundStyle(palette.error)
            }
        }
    }

    private func isMultiBinCue(_ inspected: ImageInspectionResult) -> Bool {
        Set(inspected.cueFileTracks.map { $0.fileIndex }).count > 1
    }

    @ViewBuilder
    private func summaryButtons(_ inspected: ImageInspectionResult) -> some View {
        let multiBin = isMultiBinCue(inspected)
        let readyAudio = inspected.audioTracks.filter { !$0.binUriString.isBlank && $0.sectorCount > 0 }
        let hasReadyData = !inspected.entries.isEmpty && !inspected.uriString.isBlank
        if inspected.isAudioCd {
            if readyAudio.isEmpty {
                chipButton(multiBin ? "Locate .BINs" : "Locate .BIN", systemImage: "folder", prominent: true) {
                    openPicker(multiBin ? .bins : .bin)
                }
            } else {
                if !selectedTrackNumbers.isEmpty {
                    chipButton("Rip Selected (\(selectedTrackNumbers.count))\(compressAsZip ? " .ZIP" : "")", systemImage: "archivebox", prominent: true) {
                        request(.rip(includeM3u: includeM3uPlaylist, asZip: compressAsZip, selected: selectedTrackNumbers))
                    }
                }
                chipButton("Rip All (\(readyAudio.count))\(compressAsZip ? " .ZIP" : "")", systemImage: "music.note.list", prominent: true) {
                    request(.rip(includeM3u: includeM3uPlaylist, asZip: compressAsZip, selected: nil))
                }
            }
            if hasReadyData {
                chipButton("Extract Data", systemImage: "arrow.down.doc", prominent: false) { request(.all) }
                chipButton("ZIP Data", systemImage: "archivebox", prominent: false) { request(.zip(prefix: nil, selected: nil)) }
                chipButton(entrySelectionMode ? "Done" : "Select", systemImage: "checklist", prominent: false) {
                    entrySelectionMode.toggle()
                }
            }
            chipButton(
                multiBin ? "Select .BINs" : (inspected.uriString.isBlank ? "Select .BIN" : "Switch .BIN"),
                systemImage: nil,
                prominent: false
            ) {
                openPicker(multiBin ? .bins : .bin)
            }
        } else {
            chipButton("Extract All", systemImage: "arrow.down.doc", prominent: true) { request(.all) }
            chipButton("ZIP", systemImage: "archivebox", prominent: false) { request(.zip(prefix: nil, selected: nil)) }
            chipButton(entrySelectionMode ? "Done" : "Select", systemImage: "checklist", prominent: false) {
                entrySelectionMode.toggle()
            }
            chipButton("Edit in Author", systemImage: "pencil", prominent: false) { onEditInWorkspace() }
            if !currentPath.isEmpty {
                chipButton("Extract Folder", systemImage: nil, prominent: false) { request(.folder(currentPath)) }
                chipButton("ZIP Folder", systemImage: nil, prominent: false) { request(.zip(prefix: currentPath, selected: nil)) }
            }
        }
        if let cue = inspected.cueSheetSource, !cue.isBlank {
            chipButton("View CUE", systemImage: "music.note.list", prominent: false) { showCueSheet = true }
        }
        chipButton("Disc Details", systemImage: nil, prominent: false) { onInspectProperties() }
        chipButton("Clear Disc", systemImage: "xmark", prominent: false) { clearExplorerAndResetLocalState() }
    }

    private func chipButton(_ title: String, systemImage: String?, prominent: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage = systemImage { Image(systemName: systemImage) }
                Text(title).font(DiscForgeFont.labelLarge()).lineLimit(1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .foregroundStyle(prominent ? palette.onPrimary : palette.primary)
            .background(prominent ? palette.primary : Color.clear, in: Capsule())
            .overlay(Capsule().stroke(palette.outline, lineWidth: prominent ? 0 : 1))
        }
        .buttonStyle(.plain)
    }

    // MARK: Copy protection

    private func copyProtectionCard(_ inspected: ImageInspectionResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "lock.shield")
                    .foregroundStyle(palette.warning)
                    .accessibilityLabel("Copy protection detected")
                Text("Copy Protection Detected")
                    .font(DiscForgeFont.titleSmall())
                Spacer(minLength: 8)
                Text(inspected.copyProtectionScheme ?? "Protected Disc")
                    .font(DiscForgeFont.labelSmall())
                    .fontWeight(.bold)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(palette.warning.opacity(0.25), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            Text(inspected.copyProtectionDetails ?? "Anti-copying structure or license protection detected on this optical disc image.")
                .font(DiscForgeFont.bodySmall())
            DFCaption(
                text: "Note: Plain .ISO files only store standard 2048-byte user sectors and cannot preserve physical/subchannel protection rings.",
                mono: true
            )
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.warning.opacity(0.16), in: RoundedRectangle(cornerRadius: DiscForgeRadius.medium, style: .continuous))
    }

    // MARK: CUE / BIN mapping

    private func cueBinMappingCard(_ inspected: ImageInspectionResult) -> some View {
        let grouped = Dictionary(grouping: inspected.cueFileTracks, by: { $0.fileIndex })
        let fileIndices = grouped.keys.sorted()
        let multiBin = fileIndices.count > 1
        let hasData = inspected.cueFileTracks.contains { !$0.isAudio }
        let hasAudio = inspected.cueFileTracks.contains { $0.isAudio }
        let isMixed = hasData && hasAudio
        let totalBins = fileIndices.count
        let linkedBins = fileIndices.filter { idx in grouped[idx]?.contains(where: { $0.isAttached }) == true }.count
        let totalTracks = inspected.cueFileTracks.count
        let allLinked = linkedBins == totalBins
        let headerTitle: String
        if multiBin && isMixed {
            headerTitle = "Multi-BIN Mixed Disc (\(totalBins) .BIN files)"
        } else if multiBin {
            headerTitle = "Multi-BIN Audio CD (\(totalBins) .BIN files)"
        } else if isMixed {
            headerTitle = "Binary Disc (Mixed CD • 1 .BIN file)"
        } else {
            headerTitle = "Audio CD Binary Disc (1 .BIN • \(totalTracks) Tracks)"
        }
        let headerSubtitle: String
        if multiBin {
            headerSubtitle = "\(linkedBins)/\(totalBins) .BIN files linked • Tap a file to inspect tracks"
        } else if allLinked {
            headerSubtitle = "1 .BIN linked (\(totalTracks) track(s)) • Tap to view tracks inside binary"
        } else {
            headerSubtitle = "1 .BIN file required (\(totalTracks) track(s)) • Locate/Select BIN or expand"
        }
        let allExpanded = fileIndices.allSatisfy { expandedBinFileIndices.contains($0) }

        return DFCard(fill: \.surfaceContainerLow, spacing: 8, padding: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(headerTitle).font(DiscForgeFont.titleSmall())
                    Text(headerSubtitle)
                        .font(DiscForgeFont.labelSmall())
                        .foregroundStyle(allLinked ? palette.success : palette.onSurfaceVariant)
                }
                Spacer(minLength: 8)
                Text("\(linkedBins)/\(totalBins)")
                    .font(DiscForgeFont.labelMedium())
                    .fontWeight(.bold)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(allLinked ? palette.success.opacity(0.16) : palette.primaryContainer,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if multiBin {
                        chipButton("Locate BIN (Multi)", systemImage: "plus.rectangle.on.folder", prominent: true) {
                            openPicker(.bins)
                        }
                    }
                    chipButton("Auto-Match Folder", systemImage: "folder.badge.gearshape", prominent: false) {
                        openPicker(.binFolder)
                    }
                    if totalTracks > 0 {
                        chipButton(allExpanded ? "Hide Inside" : "View Binary (\(totalTracks))",
                                   systemImage: allExpanded ? "chevron.up" : "chevron.down", prominent: false) {
                            expandedBinFileIndices = allExpanded ? [] : Set(fileIndices)
                        }
                    }
                }
            }
            ForEach(fileIndices, id: \.self) { fileIdx in
                if let fileTracks = grouped[fileIdx], let representative = fileTracks.first {
                    binFileRow(inspected: inspected, fileIdx: fileIdx, fileTracks: fileTracks, representative: representative)
                }
            }
        }
    }

    private static func trackDetailParts(_ fileTrack: InspectedCueFileTrack) -> [String] {
        var detail = ["Start LBA \(fileTrack.startSectorInFile)"]
        if fileTrack.sectorCount > 0 {
            detail.append("\(fileTrack.sectorCount) sectors")
            detail.append(fileTrack.durationMsf)
        }
        return detail
    }

    private func binFileRow(
        inspected: ImageInspectionResult,
        fileIdx: Int,
        fileTracks: [InspectedCueFileTrack],
        representative: InspectedCueFileTrack
    ) -> some View {
        let isLinked = fileTracks.contains { $0.isAttached }
        let isExpanded = expandedBinFileIndices.contains(fileIdx)
        let dataCount = fileTracks.filter { !$0.isAudio }.count
        let audioCount = fileTracks.filter { $0.isAudio }.count
        let singleTitle: String? = (fileTracks.count == 1 && !fileTracks[0].title.isBlank) ? fileTracks[0].title : nil
        var summary = [String]()
        if let title = singleTitle {
            summary.append(String(format: "Track %02d • %@", representative.trackNumber, title))
        } else {
            if dataCount > 0 { summary.append("\(dataCount) Data") }
            if audioCount > 0 { summary.append("\(audioCount) Music Track(s)") }
        }
        if isLinked && representative.fileByteSize > 0 {
            summary.append(CapacityCalculator.formatBytes(bytes: representative.fileByteSize))
        }
        let toggle = {
            withAnimation {
                if isExpanded { expandedBinFileIndices.remove(fileIdx) } else { expandedBinFileIndices.insert(fileIdx) }
            }
        }
        return VStack(alignment: .leading, spacing: 8) {
            Button(action: toggle) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Name Binary Disc")
                            .font(DiscForgeFont.labelSmall())
                            .foregroundStyle(palette.primary)
                        Text(representative.binFilename)
                            .font(DiscForgeFont.labelLarge())
                            .lineLimit(2)
                        if !summary.isEmpty {
                            Text(summary.joined(separator: " • "))
                                .font(DiscForgeFont.bodySmall())
                                .foregroundStyle(palette.onSurfaceVariant)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 8)
                    Text(isLinked ? "Linked" : "Unlinked")
                        .font(DiscForgeFont.labelSmall())
                        .fontWeight(.semibold)
                        .foregroundStyle(isLinked ? palette.success : palette.warning)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background((isLinked ? palette.success : palette.warning).opacity(0.18),
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .frame(width: 32, height: 44)
                        .accessibilityLabel(isExpanded ? "Hide binary tracks" : "View binary tracks")
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                Divider()
                ForEach(fileTracks) { fileTrack in
                    let matchingTitle: String? = !fileTrack.title.isBlank
                        ? fileTrack.title
                        : inspected.audioTracks.first(where: { $0.trackNumber == fileTrack.trackNumber && !$0.title.isBlank })?.title
                    let trackHeader: String = {
                        if !fileTrack.isAudio {
                            return String(format: "Track %02d • DATA (%@)", fileTrack.trackNumber, fileTrack.trackMode)
                        } else if let title = matchingTitle {
                            return String(format: "Track %02d • %@", fileTrack.trackNumber, title)
                        }
                        return String(format: "Track %02d • Music Track (AUDIO)", fileTrack.trackNumber)
                    }()
                    let detail = Self.trackDetailParts(fileTrack)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(trackHeader)
                            .font(DiscForgeFont.bodySmall())
                            .fontWeight(.medium)
                            .lineLimit(1)
                        DFCaption(text: detail.joined(separator: " • "), mono: true)
                    }
                    .padding(.leading, 6)
                }
            }

            HStack(spacing: 8) {
                chipButton("Select BIN", systemImage: "folder", prominent: false) {
                    locateTarget = (representative.fileIndex, representative.binFilename)
                    openPicker(.bin)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isLinked ? palette.secondaryContainer.opacity(0.55) : palette.surfaceContainerHigh,
            in: RoundedRectangle(cornerRadius: DiscForgeRadius.small, style: .continuous)
        )
    }

    // MARK: Audio section

    @ViewBuilder
    private func audioSection(_ inspected: ImageInspectionResult) -> some View {
        let readyCount = inspected.audioTracks.filter { !$0.binUriString.isBlank && $0.sectorCount > 0 }.count
        let readySelectedCount = inspected.audioTracks.filter {
            selectedTrackNumbers.contains($0.trackNumber) && !$0.binUriString.isBlank && $0.sectorCount > 0
        }.count
        DFCard(fill: \.secondaryContainer, spacing: 8, padding: 12) {
            Text("Audio CD Ripper Format")
                .font(DiscForgeFont.titleSmall())
                .foregroundStyle(palette.onSecondaryContainer)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(AudioRipFormat.allCases) { fmt in
                        DFChip(title: fmt.label, selected: selectedRipFormat == fmt) {
                            selectedRipFormat = fmt
                        }
                    }
                }
            }
            if !inspected.publisherId.isBlank {
                Text("Performer: \(inspected.publisherId)")
                    .font(DiscForgeFont.labelSmall())
                    .foregroundStyle(palette.onSecondaryContainer)
            }
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Compress output as .zip archive")
                        .font(DiscForgeFont.bodySmall())
                        .fontWeight(.medium)
                    Text("Packages Rip All / Rip Selected into a single .zip file")
                        .font(DiscForgeFont.labelSmall())
                        .opacity(0.8)
                }
                .foregroundStyle(palette.onSecondaryContainer)
                Spacer(minLength: 4)
                Toggle("", isOn: $compressAsZip).labelsHidden()
                    .accessibilityLabel("Compress output as .zip archive")
            }
            HStack(spacing: 10) {
                Text("Generate .m3u playlist on Rip All / Selected")
                    .font(DiscForgeFont.bodySmall())
                    .foregroundStyle(palette.onSecondaryContainer)
                Spacer(minLength: 4)
                Toggle("", isOn: $includeM3uPlaylist).labelsHidden()
                    .accessibilityLabel("Generate .m3u playlist")
            }
            if !inspected.audioTracks.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        DFChip(title: trackSelectionMode ? "Checklist On" : "Select Tracks", selected: trackSelectionMode) {
                            trackSelectionMode.toggle()
                        }
                        if trackSelectionMode || !selectedTrackNumbers.isEmpty {
                            Button("Select All") {
                                selectedTrackNumbers = Set(inspected.audioTracks.map { $0.trackNumber })
                            }
                            .frame(minHeight: 44)
                            Button("Clear (\(selectedTrackNumbers.count))") { selectedTrackNumbers = [] }
                                .disabled(selectedTrackNumbers.isEmpty)
                                .frame(minHeight: 44)
                        }
                        if !selectedTrackNumbers.isEmpty {
                            chipButton("Rip Selected (\(readySelectedCount))\(compressAsZip ? " .ZIP" : "")", systemImage: "archivebox", prominent: true) {
                                request(.rip(includeM3u: includeM3uPlaylist, asZip: compressAsZip, selected: selectedTrackNumbers))
                            }
                            .disabled(readySelectedCount == 0)
                            .opacity(readySelectedCount == 0 ? 0.4 : 1)
                        }
                        chipButton("Rip All (\(readyCount))\(compressAsZip ? " .ZIP" : "")", systemImage: nil, prominent: false) {
                            request(.rip(includeM3u: includeM3uPlaylist, asZip: compressAsZip, selected: nil))
                        }
                        .disabled(readyCount == 0)
                        .opacity(readyCount == 0 ? 0.4 : 1)
                    }
                }
            }
        }
        if let preview = viewModel.audioPreviewState {
            audioPreviewCard(preview)
        }
        ForEach(inspected.audioTracks) { track in
            trackRow(track)
        }
    }

    private func audioPreviewCard(_ preview: AudioPreviewState) -> some View {
        DFCard(fill: \.primaryContainer, spacing: 6, padding: 12) {
            HStack(spacing: 8) {
                Image(systemName: "waveform")
                    .foregroundStyle(palette.onPrimaryContainer)
                    .accessibilityLabel("Previewing audio")
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(format: "Previewing Track %02d • %@", preview.trackNumber, preview.trackTitle))
                        .font(DiscForgeFont.titleSmall())
                        .lineLimit(1)
                    Text("\(preview.currentMsf) / \(preview.totalMsf) • 16-bit 44.1 kHz Stereo PCM")
                        .font(DiscForgeFont.labelSmall())
                }
                .foregroundStyle(palette.onPrimaryContainer)
                Spacer(minLength: 4)
                Button {
                    viewModel.stopAudioTrackPreview()
                } label: {
                    Label("Stop", systemImage: "stop.fill").font(DiscForgeFont.labelLarge())
                }
                .buttonStyle(.bordered)
                .frame(minHeight: 44)
            }
            ProgressView(value: preview.progress)
        }
    }

    private func trackRow(_ track: InspectedAudioTrack) -> some View {
        let isBinReady = !track.binUriString.isBlank && track.sectorCount > 0
        let isPlaying = viewModel.audioPreviewState?.trackNumber == track.trackNumber
            && viewModel.audioPreviewState?.isPlaying == true
        let isChecked = selectedTrackNumbers.contains(track.trackNumber)
        var meta = [String]()
        if !track.binFilename.isBlank { meta.append(track.binFilename) }
        if isBinReady {
            meta.append(track.durationMsf)
            meta.append("\(track.sectorCount) sec")
            meta.append("~\(CapacityCalculator.formatBytes(bytes: AudioRipperEncoder.estimateRippedWavSizeBytes(track: track))) WAV")
        } else {
            meta.append("Locate/Select .BIN required")
        }
        if !track.performer.isBlank { meta.append(track.performer) }
        if !track.isrc.isBlank { meta.append("ISRC \(track.isrc)") }
        if !track.flags.isEmpty { meta.append("FLAGS " + track.flags.map { $0.code }.sorted().joined(separator: ",")) }
        let toggleSelection = {
            if isChecked { selectedTrackNumbers.remove(track.trackNumber) } else { selectedTrackNumbers.insert(track.trackNumber) }
        }
        return DFCard(fill: \.surfaceContainerLow, spacing: 8, padding: 12) {
            HStack(spacing: 8) {
                if trackSelectionMode {
                    Button(action: toggleSelection) {
                        Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                            .font(.system(size: 22))
                            .foregroundStyle(palette.primary)
                            .frame(width: 36, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Select track \(track.trackNumber)")
                }
                Button {
                    viewModel.toggleAudioTrackPreview(track)
                } label: {
                    Image(systemName: isPlaying ? "stop.fill" : "play.fill")
                        .frame(width: 44, height: 44)
                        .foregroundStyle(palette.onSecondaryContainer)
                        .background(palette.secondaryContainer, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(!isBinReady)
                .opacity(isBinReady ? 1 : 0.4)
                .accessibilityLabel(isPlaying ? "Stop preview" : "Play track preview")
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(format: "Track %02d • %@", track.trackNumber, track.title))
                        .font(DiscForgeFont.titleSmall())
                        .foregroundStyle(palette.onSurface)
                        .lineLimit(1)
                    Text(meta.joined(separator: " • "))
                        .font(DiscForgeFont.labelSmall())
                        .foregroundStyle(isBinReady ? palette.onSurfaceVariant : palette.warning)
                }
                Spacer(minLength: 4)
                chipButton("Rip \(selectedRipFormat.fileExtension.uppercased())", systemImage: "arrow.down.circle", prominent: false) {
                    request(.track(track))
                }
                .disabled(!isBinReady)
                .opacity(isBinReady ? 1 : 0.4)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if trackSelectionMode { toggleSelection() }
            }
        }
        .background(
            isChecked ? palette.primaryContainer.opacity(0.45) : Color.clear,
            in: RoundedRectangle(cornerRadius: DiscForgeRadius.medium, style: .continuous)
        )
    }

    // MARK: Search / selection / entries

    private var searchBar: some View {
        HStack(spacing: 8) {
            if !currentPath.isEmpty {
                Button(action: goUp) {
                    Image(systemName: "arrow.up")
                        .frame(width: 44, height: 44)
                        .foregroundStyle(palette.primary)
                        .background(palette.surfaceContainerHigh, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Up directory")
            }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(palette.onSurfaceVariant)
                TextField("Filter in \(currentPath.isEmpty ? "/" : currentPath)...", text: $searchQuery)
                    .font(DiscForgeFont.bodyMedium())
                    .textInputAutocapitalization(.never)
                    .dfAutocorrectionDisabled()
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .frame(width: 32, height: 44)
                            .foregroundStyle(palette.onSurfaceVariant)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(palette.surfaceContainerLow, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.outline, lineWidth: 1))
            DFChip(title: "Select", selected: entrySelectionMode) {
                entrySelectionMode.toggle()
            }
        }
    }

    private var selectionBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(selectedEntryPaths.count) item(s) checked")
                    .font(DiscForgeFont.titleSmall())
                Spacer(minLength: 4)
                Button("Select Visible") {
                    selectedEntryPaths.formUnion(visibleEntries.map { $0.path })
                }
                .disabled(visibleEntries.isEmpty)
                .frame(minHeight: 44)
                Button("Clear") { selectedEntryPaths = [] }
                    .disabled(selectedEntryPaths.isEmpty)
                    .frame(minHeight: 44)
                Button("Done") { entrySelectionMode = false }
                    .frame(minHeight: 44)
            }
            .font(DiscForgeFont.labelLarge())
            if !selectedEntryPaths.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        chipButton("Extract Selected (\(selectedEntryPaths.count))", systemImage: "arrow.down.doc", prominent: true) {
                            request(.selected(selectedEntryPaths))
                        }
                        chipButton("Compress .ZIP (\(selectedEntryPaths.count))", systemImage: "archivebox", prominent: false) {
                            request(.zip(prefix: nil, selected: selectedEntryPaths))
                        }
                    }
                }
            }
        }
        .foregroundStyle(palette.onSecondaryContainer)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.secondaryContainer, in: RoundedRectangle(cornerRadius: DiscForgeRadius.medium, style: .continuous))
    }

    private func entryRow(_ entry: InspectedDiscEntry) -> some View {
        let subtitle: String
        if entry.isDirectory {
            subtitle = entry.path
        } else if entry.inlineData != nil {
            subtitle = "\(CapacityCalculator.formatBytes(bytes: entry.sizeBytes)) • Inline UDF"
        } else {
            subtitle = "\(CapacityCalculator.formatBytes(bytes: entry.sizeBytes)) • LBA \(entry.extentLba)"
        }
        let isChecked = selectedEntryPaths.contains(entry.path)
        let toggleSelection = {
            if isChecked { selectedEntryPaths.remove(entry.path) } else { selectedEntryPaths.insert(entry.path) }
        }
        return DFCard(fill: \.surfaceContainerLow, spacing: 8, padding: 12) {
            HStack(spacing: 10) {
                if entrySelectionMode {
                    Button(action: toggleSelection) {
                        Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                            .font(.system(size: 22))
                            .foregroundStyle(palette.primary)
                            .frame(width: 36, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Select \(entry.name)")
                }
                Button {
                    if entry.isDirectory {
                        currentPath = entry.path
                        searchQuery = ""
                    } else if entrySelectionMode {
                        toggleSelection()
                    } else {
                        request(.file(entry))
                    }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: entry.isDirectory ? "folder.fill" : "doc.fill")
                            .foregroundStyle(entry.isDirectory ? palette.tertiary : palette.primary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.name)
                                .font(DiscForgeFont.titleSmall())
                                .foregroundStyle(palette.onSurface)
                                .lineLimit(1)
                            Text(subtitle)
                                .font(DiscForgeFont.labelSmall())
                                .foregroundStyle(palette.onSurfaceVariant)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button {
                    request(entry.isDirectory ? .folder(entry.path) : .file(entry))
                } label: {
                    Image(systemName: entry.isDirectory ? "square.and.arrow.down.on.square" : "arrow.down.circle")
                        .frame(width: 44, height: 44)
                        .foregroundStyle(palette.primary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(entry.isDirectory ? "Extract folder" : "Extract file")
            }
        }
        .background(
            isChecked ? palette.primaryContainer.opacity(0.45) : Color.clear,
            in: RoundedRectangle(cornerRadius: DiscForgeRadius.medium, style: .continuous)
        )
    }

    // MARK: CUE viewer

    private var cueSheetViewer: some View {
        DFNavigationContainer {
            ScrollView([.vertical, .horizontal]) {
                Text(inspected?.cueSheetSource ?? "")
                    .font(DiscForgeFont.mono(11))
                    .textSelection(.enabled)
                    .padding(12)
            }
            .background(palette.surfaceContainerHigh)
            .navigationTitle(inspected?.filename ?? "CUE")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        UIPasteboard.general.string = inspected?.cueSheetSource ?? ""
                        showCueSheet = false
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Close") { showCueSheet = false }
                }
            }
        }
    }
}

// MARK: - Image properties

struct ImagePropertiesScreen: View {
    @Environment(\.palette) private var palette
    @ObservedObject var viewModel: DiscForgeViewModel
    var onOpenImage: () -> Void = {}

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Text("Disc Details Dashboard")
                        .font(DiscForgeFont.headlineSmall())
                        .foregroundStyle(palette.onSurface)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(action: onOpenImage) {
                        Text("Open ISO")
                            .font(DiscForgeFont.labelLarge())
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .foregroundStyle(palette.primary)
                            .overlay(Capsule().stroke(palette.outline, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }

                DiscDetailsDashboardCard(
                    inspected: viewModel.inspectedImage,
                    onOpenDiscClick: onOpenImage
                )

                if let inspected = viewModel.inspectedImage {
                    integrityCard(inspected)
                    checksumCard
                    propertiesCard(inspected)
                } else {
                    DFCard(fill: \.surfaceContainerLow, spacing: 8, padding: 20) {
                        Text("No image selected")
                            .font(DiscForgeFont.titleMedium())
                            .foregroundStyle(palette.onSurface)
                        Text("Open an existing .iso or .bin optical image to inspect volume descriptors, UDF revision, ISO 9660 level, sector counts, bootable status, checksums, and run an integrity audit.")
                            .font(DiscForgeFont.bodySmall())
                            .foregroundStyle(palette.onSurfaceVariant)
                    }
                }
            }
            .padding(16)
        }
        .background(palette.background)
    }

    private func integrityCard(_ inspected: ImageInspectionResult) -> some View {
        let tint = inspected.integrity.isValid ? palette.success : palette.warning
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: inspected.integrity.isValid ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(tint)
                Text(inspected.integrity.summary)
                    .font(DiscForgeFont.titleMedium())
                    .foregroundStyle(palette.onSurface)
            }
            ForEach(Array(inspected.integrity.checks.enumerated()), id: \.offset) { _, chk in
                Text("✓ \(chk)")
                    .font(DiscForgeFont.bodySmall())
                    .foregroundStyle(palette.onSurface)
            }
            ForEach(Array(inspected.integrity.warnings.enumerated()), id: \.offset) { _, warn in
                Text("! \(warn)")
                    .font(DiscForgeFont.bodySmall())
                    .foregroundStyle(palette.error)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: DiscForgeRadius.medium, style: .continuous))
    }

    private var checksumCard: some View {
        DFCard(fill: \.surfaceContainerHigh, spacing: 10, padding: 16) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cryptographic Checksums")
                        .font(DiscForgeFont.titleMedium())
                        .foregroundStyle(palette.onSurface)
                    Text("Verify MD5, SHA-1, and SHA-256 hashes of the disc image file.")
                        .font(DiscForgeFont.bodySmall())
                        .foregroundStyle(palette.onSurfaceVariant)
                }
                Spacer(minLength: 4)
                Button {
                    viewModel.computeOpenedImageChecksums()
                } label: {
                    Text(viewModel.isComputingChecksums ? "Hashing..." : "Compute")
                        .font(DiscForgeFont.labelLarge())
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .foregroundStyle(palette.onPrimary)
                        .background(viewModel.isComputingChecksums ? palette.primary.opacity(0.35) : palette.primary, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isComputingChecksums)
            }
            if viewModel.isComputingChecksums {
                ProgressView().frame(maxWidth: .infinity)
            }
            if let hash = viewModel.checksumResult {
                checksumRow("MD5", hash.md5)
                checksumRow("SHA-1", hash.sha1)
                checksumRow("SHA-256", hash.sha256)
            }
        }
    }

    private func checksumRow(_ label: String, _ value: String) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(DiscForgeFont.labelSmall())
                    .foregroundStyle(palette.primary)
                Text(value)
                    .font(DiscForgeFont.mono(12))
                    .foregroundStyle(palette.onSurface)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 4)
            Button {
                UIPasteboard.general.string = value
            } label: {
                Image(systemName: "doc.on.doc")
                    .frame(width: 36, height: 36)
                    .foregroundStyle(palette.primary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Copy \(label) checksum")
        }
    }

    private func propertiesCard(_ i: ImageInspectionResult) -> some View {
        DFCard(spacing: 8, padding: 16) {
            propertyRow("Image Filename", i.filename)
            propertyRow("Image Format", i.imageFormat)
            propertyRow("Filesystem Type", i.filesystemSummary)
            propertyRow("ISO 9660 Level", i.iso9660Level ?? "Not present")
            propertyRow("Joliet Extension", i.hasJoliet ? "Present (UCS-2BE)" : "No")
            propertyRow("Rock Ridge Extension", i.hasRockRidge ? "Present (SUSP/RRIP)" : "No")
            propertyRow("UDF Revision", i.udfRevision ?? "Not present")
            propertyRow("Volume Label", i.volumeLabel)
            propertyRow("Total Image Size", "\(CapacityCalculator.formatBytes(bytes: i.totalImageBytes)) (\(i.totalImageBytes) B)")
            propertyRow("Sector Count", "\(i.sectorCount)")
            propertyRow("Sector Size", "\(i.sectorSize) bytes")
            propertyRow("File Count", "\(i.fileCount)")
            propertyRow("Directory Count", "\(i.directoryCount)")
            propertyRow("Creation Timestamp", i.creationTimestamp)
            propertyRow("Disc Capacity Profile", i.discCapacityProfile)
            propertyRow("Bootable Status", i.isBootable ? (i.bootDetails ?? "El Torito Bootable") : "Non-bootable")
            if !i.systemId.isBlank { propertyRow("System Identifier", i.systemId) }
            if !i.publisherId.isBlank { propertyRow("Publisher Identifier", i.publisherId) }
            if !i.applicationId.isBlank { propertyRow("Application Identifier", i.applicationId) }
            propertyRow(
                "Copy Protection",
                i.hasCopyProtection
                    ? (i.copyProtectionDetails ?? "Detected (Flagged)")
                    : "None detected (Plain data sectors)"
            )
            if let scheme = i.copyProtectionScheme { propertyRow("Protection Scheme", scheme) }
        }
    }

    private func propertyRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label)
                .font(DiscForgeFont.bodySmall())
                .foregroundStyle(palette.onSurfaceVariant)
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(0.42)
            Text(value)
                .font(DiscForgeFont.bodySmall().weight(.semibold))
                .foregroundStyle(palette.onSurface)
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(0.58)
        }
    }
}
