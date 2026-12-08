import SwiftUI
import UniformTypeIdentifiers

struct DiscConverterScreen: View {
    @Environment(\.palette) private var palette
    let viewModel: DiscForgeViewModel

    @State private var targetFormat: DiscConvertFormat = .iso
    @State private var showSourcePicker = false

    private var primaryDisplayName: String {
        let base = (viewModel.converterSourceFilename ?? "disc").substringBeforeLast(".")
        return "\(base.isBlank ? "disc" : base).\(targetFormat.fileExtension)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("CDs & Optical Image Converter").font(DiscForgeFont.headlineSmall())
                DFCaption(text: "Convert optical disc images offline between .ISO, .BIN/.CUE, .MDF/.MDS, and raw 2048/2352/2448 optical formats.")

                DFCard {
                    Text("1. Source Disc Image (.iso / .bin / .mdf / .img)").font(DiscForgeFont.titleMedium())
                    DFPrimaryButton(
                        title: viewModel.converterSourceFilename ?? "Select Source Disc Image",
                        systemImage: "folder",
                        enabled: !viewModel.converterIsConverting
                    ) { showSourcePicker = true }

                    if let layout = viewModel.converterDetectedLayout, viewModel.converterSourceFilename != nil {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Detected: \(layout.detectedFormatLabel)")
                                .font(DiscForgeFont.titleSmall())
                            Text("\(CapacityCalculator.formatBytes(bytes: viewModel.converterSourceBytes)) • \(layout.sectorCount) sectors x \(layout.physicalSectorSize) B")
                                .font(DiscForgeFont.bodySmall())
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.primaryContainer.opacity(0.45), in: RoundedRectangle(cornerRadius: DiscForgeRadius.small, style: .continuous))
                    }
                }

                DFCard(spacing: 8) {
                    Text("2. Output Format").font(DiscForgeFont.titleMedium())
                    ForEach(DiscConvertFormat.allCases) { fmt in
                        DFRadioRow(
                            title: fmt.label,
                            subtitle: fmt.description,
                            selected: targetFormat == fmt,
                            enabled: !viewModel.converterIsConverting
                        ) { targetFormat = fmt }
                    }
                }

                if viewModel.converterIsConverting {
                    DFCard(fill: \.surfaceContainerHigh, spacing: 8, padding: 14) {
                        Text("Converting sectors (\(Int(viewModel.converterProgress * 100))%)...").font(DiscForgeFont.titleSmall())
                        ProgressView(value: Double(viewModel.converterProgress))
                    }
                }

                if let msg = viewModel.converterStatus {
                    HStack(spacing: 8) {
                        Image(systemName: "opticaldisc")
                        Text(msg).font(DiscForgeFont.bodySmall())
                        Spacer(minLength: 0)
                    }
                    .padding(12)
                    .background(palette.secondaryContainer, in: RoundedRectangle(cornerRadius: DiscForgeRadius.medium, style: .continuous))
                }

                DFExportButton(
                    title: "Convert & Save as \(targetFormat.label)",
                    systemImage: "arrow.left.arrow.right",
                    enabled: viewModel.converterDetectedLayout != nil && !viewModel.converterIsConverting
                ) { folder in
                    viewModel.convertOpticalImage(
                        targetFormat: targetFormat,
                        folder: folder,
                        primaryDisplayName: primaryDisplayName,
                        writeSidecar: targetFormat == .binCue || targetFormat == .mdfMds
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
    }
}
