import SwiftUI
import UniformTypeIdentifiers

struct DiscConverterScreen: View {
    @Environment(\.palette) private var palette
    @ObservedObject var viewModel: DiscForgeViewModel
    var onOpenExplorer: () -> Void = {}

    @State private var targetFormat: DiscConvertFormat = .iso
    @State private var showSourcePicker = false
    @State private var showDescriptorPicker = false
    @State private var showTracksInspector = false
    @State private var showSidecarPreview = false

    private var layout: DetectedOpticalImageLayout? { viewModel.converterDetectedLayout }
    private var options: DiscConversionOptions { viewModel.converterOptions }
    private var isConverting: Bool { viewModel.converterIsConverting }

    private var primaryDisplayName: String {
        let base = (viewModel.converterSourceFilename ?? "disc").substringBeforeLast(".")
        return "\(base.isBlank ? "disc" : base).\(targetFormat.fileExtension)"
    }

    private var canConvert: Bool {
        guard let layout = layout else { return false }
        return !layout.isDescriptorOnly
            && (layout.chdInfo?.isReadableCodec ?? true)
            && !isConverting
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                hero
                sourceCard
                formatCard
                optionsCard
                if isConverting { progressCard }
                if let msg = viewModel.converterStatus { statusBanner(msg) }
                if let report = viewModel.converterLastReport { reportCard(report) }

                DFExportButton(
                    title: "Convert & Save as \(targetFormat.label)",
                    systemImage: "arrow.left.arrow.right",
                    enabled: canConvert
                ) { folder in
                    viewModel.convertOpticalImage(
                        targetFormat: targetFormat,
                        folder: folder,
                        primaryDisplayName: primaryDisplayName,
                        writeSidecar: targetFormat.sidecarExtension != nil
                    )
                }
            }
            .padding(16)
        }
        .background(palette.background)
        .fileImporter(isPresented: $showSourcePicker, allowedContentTypes: [.item], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                viewModel.pickConverterSource(url)
            }
        }
        .fileImporter(isPresented: $showDescriptorPicker, allowedContentTypes: [.item], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                viewModel.pickConverterDescriptor(url)
            }
        }
    }

    // MARK: Hero

    private var hero: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.left.arrow.right").foregroundStyle(palette.primary)
                Text("CDs & Optical Image Converter")
                    .font(DiscForgeFont.titleLarge())
                    .fontWeight(.bold)
            }
            DFCaption(text: "Convert offline between .ISO, .BIN/.CUE, CloneCD (.CCD/.IMG), MAME .CHD (v4 Zlib & v5), .MDF/.MDS, and raw 2048/2352/2448 optical discs.")
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                colors: [palette.primaryContainer.opacity(0.65), palette.surfaceContainerHigh],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
    }

    // MARK: 1. Source

    private var sourceCard: some View {
        DFCard {
            HStack {
                Text("1. Source Optical Image").font(DiscForgeFont.titleMedium())
                Spacer()
                if viewModel.converterSourceFilename != nil && !isConverting {
                    Button {
                        viewModel.clearConverterSource()
                    } label: {
                        Label("Clear", systemImage: "xmark")
                            .font(DiscForgeFont.labelMedium())
                    }
                    .buttonStyle(.borderless)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("converter_clear_source_button")
                }
            }
            DFCaption(text: "Supported inputs: .iso, .bin, .ccd, .img, .chd, .mdf, .cue", mono: true)

            DFPrimaryButton(
                title: layout?.isDescriptorOnly == true
                    ? "Select Paired .IMG / .BIN Data Image"
                    : (viewModel.converterSourceFilename ?? "Select Source Optical Image"),
                systemImage: "folder",
                enabled: !isConverting
            ) { showSourcePicker = true }

            HStack(spacing: 8) {
                DFSecondaryButton(
                    title: viewModel.converterDescriptorFilename ?? "Attach .CCD / .CUE Sheet",
                    systemImage: "doc.text"
                ) { showDescriptorPicker = true }
                .disabled(isConverting)
                if viewModel.converterDescriptorFilename != nil && !isConverting {
                    Button {
                        viewModel.clearConverterDescriptor()
                    } label: {
                        Image(systemName: "xmark.circle").frame(width: 44, height: 44)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Detach descriptor sheet")
                }
            }

            if let layout = layout, viewModel.converterSourceFilename != nil {
                layoutDetails(layout)
            }
        }
    }

    private func layoutDetails(_ layout: DetectedOpticalImageLayout) -> some View {
        let isWarn = layout.isDescriptorOnly || layout.chdInfo?.isReadableCodec == false
        let tracks = layout.tracks.isEmpty ? (viewModel.converterParsedSheet?.tracks ?? []) : layout.tracks
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: isWarn ? "exclamationmark.triangle" : "opticaldisc")
                Text(layout.detectedFormatLabel)
                    .font(DiscForgeFont.titleSmall())
            }

            if layout.isDescriptorOnly {
                Text("CloneCD/CUE descriptor loaded. Tap \"Select Paired .IMG / .BIN Data Image\" above to finish loading.")
                    .font(DiscForgeFont.bodySmall())
            } else {
                let sub = layout.subchannelBytes > 0 ? " (+\(layout.subchannelBytes)B subchannel)" : ""
                Text("\(CapacityCalculator.formatBytes(bytes: viewModel.converterSourceBytes)) • \(layout.sectorCount) sectors x \(layout.physicalSectorSize) B\(sub)")
                    .font(DiscForgeFont.bodySmall())
            }

            if let chd = layout.chdInfo {
                DFCaption(
                    text: "CHD v\(chd.version) • \(chd.totalHunks) hunks (\(chd.hunkBytes) B/hunk, unit \(chd.unitBytes) B) • Raw SHA-1: \(chd.rawSha1Hex.prefix(12))...",
                    mono: true
                )
                if let reason = chd.unsupportedCodecReason {
                    Text(reason)
                        .font(DiscForgeFont.bodySmall())
                        .foregroundStyle(palette.error)
                }
            }

            HStack(spacing: 8) {
                if !tracks.isEmpty || layout.chdInfo != nil {
                    Button {
                        withAnimation { showTracksInspector.toggle() }
                    } label: {
                        Label("\(max(tracks.count, 1)) Track(s)", systemImage: showTracksInspector ? "chevron.up" : "chevron.down")
                            .font(DiscForgeFont.labelMedium())
                    }
                    .buttonStyle(.borderless)
                    .frame(minHeight: 44)
                }
                if !layout.isDescriptorOnly && !layout.isChd {
                    Button {
                        if viewModel.inspectConverterSourceInExplorer() { onOpenExplorer() }
                    } label: {
                        Label("Explore Files", systemImage: "magnifyingglass")
                            .font(DiscForgeFont.labelMedium())
                    }
                    .buttonStyle(.borderless)
                    .disabled(isConverting)
                    .frame(minHeight: 44)
                }
            }

            if showTracksInspector {
                VStack(alignment: .leading, spacing: 4) {
                    if tracks.isEmpty {
                        Text("Single data track (LBA 0 • \(layout.sectorCount) sectors)")
                            .font(DiscForgeFont.labelSmall())
                    } else {
                        ForEach(tracks) { trk in
                            Text(String(format: "Track %02d • %@ • LBA %d (%d frames)", trk.trackNumber, trk.modeLabel, trk.startLba, trk.frameCount))
                                .font(DiscForgeFont.mono(11))
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.surface.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            (isWarn ? palette.tertiaryContainer.opacity(0.55) : palette.primaryContainer.opacity(0.45)),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    // MARK: 2. Format

    private var formatCard: some View {
        DFCard(spacing: 8) {
            Text("2. Target Output Format").font(DiscForgeFont.titleMedium())
            ForEach(DiscConvertFormat.allCases) { fmt in
                DFRadioRow(
                    title: fmt.label,
                    subtitle: fmt.description,
                    selected: targetFormat == fmt,
                    enabled: !isConverting
                ) { targetFormat = fmt }
            }
        }
    }

    // MARK: 3. Options

    private var chdLevelBinding: Binding<Double> {
        Binding(
            get: { Double(options.chdZlibLevel) },
            set: { raw in
                let level = min(max(Int(raw.rounded()), 1), 9)
                viewModel.updateConverterOptions { var o = $0; o.chdZlibLevel = level; return o }
            }
        )
    }

    private var optionsCard: some View {
        DFCard {
            Text("3. Conversion Options").font(DiscForgeFont.titleMedium())

            Text("Sector Layout Handling")
                .font(DiscForgeFont.labelMedium())
                .foregroundStyle(palette.onSurfaceVariant)
            HStack(spacing: 8) {
                let modes: [(ConverterSectorOverride, String)] = [
                    (.auto, "Auto"), (.mode1, "Mode 1"), (.mode2Xa, "Mode 2 XA")
                ]
                ForEach(modes, id: \.1) { item in
                    DFChip(title: item.1, selected: options.sectorOverride == item.0) {
                        if !isConverting {
                            viewModel.updateConverterOptions { var o = $0; o.sectorOverride = item.0; return o }
                        }
                    }
                }
            }

            if targetFormat == .chd {
                Divider()
                HStack(spacing: 6) {
                    Image(systemName: "archivebox")
                    Text("MAME CHD Archive Settings").font(DiscForgeFont.titleSmall())
                }
                HStack(spacing: 8) {
                    ForEach(ChdOutputMode.allCases) { mode in
                        DFChip(title: mode.shortLabel, selected: options.chdOutputMode == mode) {
                            if !isConverting {
                                viewModel.updateConverterOptions { var o = $0; o.chdOutputMode = mode; return o }
                            }
                        }
                    }
                }
                if options.chdOutputMode == .v4Zlib {
                    let level = options.chdZlibLevel
                    let levelName = level <= 3 ? "Fast" : (level <= 6 ? "Balanced" : "Best Ratio")
                    HStack {
                        Text("Deflate Compression Level").font(DiscForgeFont.bodySmall())
                        Spacer()
                        Text("Level \(level) (\(levelName))")
                            .font(DiscForgeFont.labelMedium())
                            .foregroundStyle(palette.primary)
                    }
                    Slider(value: chdLevelBinding, in: 1...9, step: 1)
                        .disabled(isConverting)
                }
            }

            if targetFormat == .ccdImg {
                Divider()
                toggleRow(
                    title: "CloneCD Raw + 96B Subchannels (2448 B)",
                    detail: "Off writes standard 2352 B/sector .img + .ccd; On appends 96-byte P-W subcode frames.",
                    isOn: options.ccdInclude2448Subchannel
                ) { checked in
                    viewModel.updateConverterOptions { var o = $0; o.ccdInclude2448Subchannel = checked; return o }
                }
            }

            Divider()
            toggleRow(
                title: "Compute SHA-1 & CRC-32 Checksums",
                detail: "Generates verification hashes for converted output files.",
                isOn: options.verifyChecksums
            ) { checked in
                viewModel.updateConverterOptions { var o = $0; o.verifyChecksums = checked; return o }
            }
        }
    }

    private func toggleRow(title: String, detail: String, isOn: Bool, onChange: @escaping (Bool) -> Void) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(DiscForgeFont.bodyMedium()).fontWeight(.medium)
                DFCaption(text: detail)
            }
            Toggle("", isOn: Binding(get: { isOn }, set: { if !isConverting { onChange($0) } }))
                .labelsHidden()
                .disabled(isConverting)
                .accessibilityLabel(title)
        }
    }

    // MARK: Progress, status, report

    private var progressCard: some View {
        DFCard(fill: \.surfaceContainerHigh, spacing: 8, padding: 14) {
            HStack {
                Text("Converting sectors (\(Int(viewModel.converterProgress * 100))%)...")
                    .font(DiscForgeFont.titleSmall())
                Spacer()
                Button {
                    viewModel.cancelConverterTask()
                } label: {
                    Label("Cancel", systemImage: "xmark.circle")
                        .font(DiscForgeFont.labelMedium())
                }
                .buttonStyle(.borderless)
                .frame(minHeight: 44)
                .accessibilityIdentifier("converter_cancel_button")
            }
            ProgressView(value: Double(viewModel.converterProgress))
        }
    }

    private func statusBanner(_ msg: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "opticaldisc")
            Text(msg).font(DiscForgeFont.bodySmall())
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(palette.secondaryContainer, in: RoundedRectangle(cornerRadius: DiscForgeRadius.medium, style: .continuous))
    }

    private func reportCard(_ report: DiscConversionReport) -> some View {
        DFCard(fill: \.surfaceContainerHigh, spacing: 6, padding: 14) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(palette.primary)
                Text("Conversion Summary").font(DiscForgeFont.titleSmall()).fontWeight(.bold)
            }
            Text("\(report.primaryOutputFilename) (\(CapacityCalculator.formatBytes(bytes: report.outputBytes)))"
                 + (report.sidecarOutputFilename.map { " + \($0)" } ?? ""))
                .font(DiscForgeFont.bodySmall())
                .fontWeight(.medium)
            DFCaption(text: "Sectors: \(report.sectorCount) x \(report.outputSectorSize) B • Time: \(report.elapsedMs) ms", mono: true)
            if let saved = report.compressionSavedPercent {
                let label = saved >= 0
                    ? "Space saved: \(String(format: "%.1f", saved))% (\(CapacityCalculator.formatBytes(bytes: report.inputBytes)) -> \(CapacityCalculator.formatBytes(bytes: report.outputBytes)))"
                    : "Archive overhead: \(CapacityCalculator.formatBytes(bytes: report.outputBytes))"
                Text(label)
                    .font(DiscForgeFont.labelSmall())
                    .foregroundStyle(palette.primary)
            }
            if let crc = report.crc32Hex {
                Text("CRC-32: \(crc)").font(DiscForgeFont.mono(11)).textSelection(.enabled)
            }
            if let sha = report.sha1Hex {
                Text("SHA-1: \(sha)").font(DiscForgeFont.mono(11)).textSelection(.enabled)
            }
            if let preview = report.generatedSidecarPreview, !preview.isBlank {
                Button {
                    withAnimation { showSidecarPreview.toggle() }
                } label: {
                    Label("Preview Generated Sidecar", systemImage: showSidecarPreview ? "chevron.up" : "chevron.down")
                        .font(DiscForgeFont.labelMedium())
                }
                .buttonStyle(.borderless)
                .frame(minHeight: 44)
                if showSidecarPreview {
                    Text(preview)
                        .font(DiscForgeFont.mono(11))
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
    }
}
