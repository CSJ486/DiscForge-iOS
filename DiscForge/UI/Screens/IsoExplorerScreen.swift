import SwiftUI
import UniformTypeIdentifiers
import UIKit

// MARK: - ISO / UDF Explorer

/// What the user asked to export; kept while the destination dialog is on screen.
private enum ExplorerExport {
    case file(InspectedDiscEntry)
    case folder(String)
    case all
    case track(InspectedAudioTrack)
    case allTracks
}

struct IsoExplorerScreen: View {
    @Environment(\.palette) private var palette
    let viewModel: DiscForgeViewModel
    var onEditInWorkspace: () -> Void = {}
    var onInspectProperties: () -> Void = {}

    @State private var currentPath = ""
    @State private var searchQuery = ""
    @State private var selectedRipFormat: AudioRipFormat = .wav
    @State private var showImagePicker = false
    @State private var showCuePicker = false
    @State private var showBinPicker = false
    @State private var pendingExport: ExplorerExport?
    @State private var showDestination = false

    private var inspected: ImageInspectionResult? { viewModel.inspectedImage }

    private var visibleEntries: [InspectedDiscEntry] {
        guard let inspected = inspected else { return [] }
        let base: [InspectedDiscEntry]
        if !searchQuery.isBlank {
            base = inspected.entries.filter { $0.name.localizedCaseInsensitiveContains(searchQuery) }
        } else {
            base = inspected.entries.filter { $0.path.substringBeforeLast("/", missingDelimiterValue: "") == currentPath }
        }
        return base.sorted { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            return a.name.lowercased() < b.name.lowercased()
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                header
                if viewModel.isInspecting {
                    ProgressView().frame(maxWidth: .infinity)
                }
                if let msg = viewModel.extractionProgress {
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
                    if inspected.isAudioCd {
                        audioSection(inspected)
                    }
                    if !inspected.isAudioCd || !inspected.entries.isEmpty {
                        searchBar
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
        .onChange(of: inspected?.filename) { _, _ in
            currentPath = ""
            searchQuery = ""
        }
        .exportDestinationDialog(isPresented: $showDestination) { folder in
            performExport(folder: folder)
        }
        .fileImporter(isPresented: $showImagePicker, allowedContentTypes: [.item], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                viewModel.openAndInspectIso(url)
            }
        }
        .fileImporter(isPresented: $showCuePicker, allowedContentTypes: [.item], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                viewModel.openCueSheetForExplorer(url)
            }
        }
        .fileImporter(isPresented: $showBinPicker, allowedContentTypes: [.item], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                viewModel.locateAudioBinForExplorer(url)
            }
        }
    }

    // MARK: Actions

    private func request(_ export: ExplorerExport) {
        pendingExport = export
        showDestination = true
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
        case .track(let track):
            viewModel.ripSingleAudioTrack(track, format: selectedRipFormat, folder: folder)
        case .allTracks:
            viewModel.ripAllAudioTracksToFolder(selectedRipFormat, folder: folder)
        }
    }

    private func goUp() {
        currentPath = currentPath.substringBeforeLast("/", missingDelimiterValue: "")
    }

    // MARK: Sections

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
            HStack(spacing: 8) {
                DFSecondaryButton(title: "Open .CUE", systemImage: "music.note.list") { showCuePicker = true }
                DFPrimaryButton(title: "Open Image", systemImage: "folder") { showImagePicker = true }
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

    @ViewBuilder
    private func summaryButtons(_ inspected: ImageInspectionResult) -> some View {
        if inspected.isAudioCd {
            if inspected.uriString.isBlank {
                chipButton("Locate .BIN", systemImage: "folder", prominent: true) { showBinPicker = true }
            } else {
                chipButton("Rip All (\(selectedRipFormat.fileExtension.uppercased()))", systemImage: "music.note.list", prominent: true) {
                    request(.allTracks)
                }
                if !inspected.entries.isEmpty {
                    chipButton("Extract Data", systemImage: "arrow.down.doc", prominent: false) { request(.all) }
                }
            }
            chipButton(inspected.uriString.isBlank ? "Select .BIN" : "Switch .BIN", systemImage: nil, prominent: false) {
                showBinPicker = true
            }
        } else {
            chipButton("Extract All", systemImage: "arrow.down.doc", prominent: true) { request(.all) }
            chipButton("Edit in Author", systemImage: "pencil", prominent: false) { onEditInWorkspace() }
            if !currentPath.isEmpty {
                chipButton("Extract Folder", systemImage: nil, prominent: false) { request(.folder(currentPath)) }
            }
        }
        chipButton("Properties", systemImage: nil, prominent: false) { onInspectProperties() }
    }

    private func chipButton(_ title: String, systemImage: String?, prominent: Bool, action: @escaping () -> Void) -> some View {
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

    @ViewBuilder
    private func audioSection(_ inspected: ImageInspectionResult) -> some View {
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
        }
        ForEach(inspected.audioTracks) { track in
            trackRow(track, canRip: !inspected.uriString.isBlank)
        }
    }

    private func trackRow(_ track: InspectedAudioTrack, canRip: Bool) -> some View {
        var meta: [String] = [track.durationMsf, "\(track.sectorCount) sec"]
        if !track.performer.isBlank { meta.append(track.performer) }
        if !track.isrc.isBlank { meta.append("ISRC \(track.isrc)") }
        if !track.flags.isEmpty { meta.append("FLAGS " + track.flags.map { $0.code }.sorted().joined(separator: ",")) }
        let enabled = canRip && track.sectorCount > 0
        return DFCard(fill: \.surfaceContainerLow, spacing: 8, padding: 12) {
            HStack(spacing: 10) {
                Image(systemName: "waveform")
                    .foregroundStyle(palette.primary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(format: "Track %02d • %@", track.trackNumber, track.title))
                        .font(DiscForgeFont.titleSmall())
                        .foregroundStyle(palette.onSurface)
                    Text(meta.joined(separator: " • "))
                        .font(DiscForgeFont.labelSmall())
                        .foregroundStyle(palette.onSurfaceVariant)
                }
                Spacer(minLength: 4)
                chipButton("Rip \(selectedRipFormat.fileExtension.uppercased())", systemImage: "arrow.down.circle", prominent: false) {
                    request(.track(track))
                }
                .disabled(!enabled)
                .opacity(enabled ? 1 : 0.4)
            }
        }
    }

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
                    .autocorrectionDisabled()
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(palette.surfaceContainerLow, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.outline, lineWidth: 1))
        }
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
        return DFCard(fill: \.surfaceContainerLow, spacing: 8, padding: 12) {
            HStack(spacing: 12) {
                Button {
                    if entry.isDirectory {
                        currentPath = entry.path
                        searchQuery = ""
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
                        .frame(width: 40, height: 40)
                        .foregroundStyle(palette.primary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(entry.isDirectory ? "Extract folder" : "Extract file")
            }
        }
    }
}

// MARK: - Image properties

struct ImagePropertiesScreen: View {
    @Environment(\.palette) private var palette
    let viewModel: DiscForgeViewModel
    var onOpenImage: () -> Void = {}

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Text("Image Properties & Integrity")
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
