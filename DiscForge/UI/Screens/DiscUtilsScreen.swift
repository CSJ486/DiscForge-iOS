import SwiftUI
import UniformTypeIdentifiers

struct DiscUtilsScreen: View {
    @Environment(\.palette) private var palette
    @Environment(\.openURL) private var openURL
    @ObservedObject var viewModel: DiscForgeViewModel

    @State private var lbaInput = "0"
    @State private var calcLbaInput = "16"
    @State private var calcSectorSize = 2048
    @State private var showOpenPicker = false

    private var calcText: String {
        DiscUtilsEngine.calculateDiscAddresses(
            lba: Int(calcLbaInput) ?? 0,
            sectorSize: calcSectorSize,
            heads: 2,
            spt: 18
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("DiscUtils Low-Level Toolkit").font(DiscForgeFont.headlineSmall())
                        DFCaption(text: "Inspired by github.com/DiscUtils/DiscUtils • Sector hex viewer, MBR/FAT/ISO/UDF/VHD analyzer & tools")
                    }
                    Spacer(minLength: 0)
                    Button {
                        if let url = URL(string: "https://github.com/DiscUtils/DiscUtils") { openURL(url) }
                    } label: {
                        Image(systemName: "arrow.up.right.square")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open DiscUtils GitHub")
                }

                if let msg = viewModel.discUtilsStatus {
                    Text(msg)
                        .font(DiscForgeFont.bodySmall())
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.secondaryContainer, in: RoundedRectangle(cornerRadius: DiscForgeRadius.medium, style: .continuous))
                }

                DFPrimaryButton(
                    title: viewModel.discUtilsAnalysis?.filename ?? "Open Image (.iso / .bin / .img / .ima / .vhd)",
                    systemImage: "magnifyingglass"
                ) { showOpenPicker = true }

                if let analysis = viewModel.discUtilsAnalysis {
                    analysisCard(analysis)
                    hexInspector(analysis)
                }

                calculatorCard
            }
            .padding(16)
        }
        .background(palette.background)
        .onChange(of: viewModel.discUtilsSectorLba) { newValue in lbaInput = String(newValue) }
        .fileImporter(isPresented: $showOpenPicker, allowedContentTypes: [.item], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                viewModel.openDiscUtils(url)
            }
        }
    }

    private func analysisCard(_ analysis: DiscUtilsAnalysis) -> some View {
        DFCard {
            Text(analysis.detectedContainer).font(DiscForgeFont.titleMedium())
            Text("\(analysis.geometrySummary) • Total \(CapacityCalculator.formatBytes(bytes: analysis.totalBytes))")
                .font(DiscForgeFont.bodySmall())
                .foregroundStyle(palette.primary)
            Divider()
            ForEach(Array(analysis.partitionOrVolumeLines.enumerated()), id: \.offset) { _, line in
                Text("• \(line)").font(DiscForgeFont.bodySmall())
            }
            Divider()
            DFExportButton(title: "Extract Sector 0 (512B)", systemImage: "arrow.down.circle", prominent: false) { folder in
                viewModel.extractDiscUtilsSector0(folder: folder)
            }
            if !analysis.isVhdFixed {
                DFExportButton(title: "Wrap IMG -> Fixed .VHD", systemImage: "externaldrive", prominent: false) { folder in
                    viewModel.convertDiscUtilsImgToVhd(folder: folder)
                }
            } else {
                DFExportButton(title: "Extract Fixed .VHD -> .IMG", systemImage: "externaldrive", prominent: false) { folder in
                    viewModel.convertDiscUtilsVhdToImg(folder: folder)
                }
            }
        }
    }

    private func hexInspector(_ analysis: DiscUtilsAnalysis) -> some View {
        let quick: [(Int, String)] = [(0, "LBA 0 (MBR/BPB)"), (16, "LBA 16 (PVD)"), (17, "LBA 17 (El Torito)"), (256, "LBA 256 (UDF AVDP)")]
        let hex = viewModel.discUtilsSectorHex.isBlank ? analysis.lba0HexDump : viewModel.discUtilsSectorHex
        return DFCard(fill: \.surfaceContainerHigh, spacing: 10, padding: 14) {
            Text("Sector Hex & ASCII Inspector").font(DiscForgeFont.titleMedium())
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(quick, id: \.0) { item in
                        DFChip(title: item.1, selected: viewModel.discUtilsSectorLba == item.0) {
                            viewModel.readDiscUtilsSector(item.0)
                        }
                    }
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                DFTextField(title: "Custom LBA", text: Binding(
                    get: { lbaInput },
                    set: { lbaInput = String($0.filter { $0.isNumber }.prefix(10)) }
                ), keyboard: .numberPad, monospaced: true)
                Button {
                    viewModel.readDiscUtilsSector(max(viewModel.discUtilsSectorLba - 1, 0))
                } label: {
                    Image(systemName: "chevron.left").frame(width: 44, height: 44)
                }
                .buttonStyle(.bordered)
                .disabled(viewModel.discUtilsSectorLba <= 0)
                .accessibilityLabel("Previous sector")
                Button {
                    viewModel.readDiscUtilsSector(viewModel.discUtilsSectorLba + 1)
                } label: {
                    Image(systemName: "chevron.right").frame(width: 44, height: 44)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Next sector")
                DFSecondaryButton(title: "Read") {
                    viewModel.readDiscUtilsSector(max(Int(lbaInput) ?? 0, 0))
                }
                .frame(maxWidth: 100)
            }
            ScrollView(.horizontal) {
                Text(hex)
                    .font(DiscForgeFont.mono(11))
                    .textSelection(.enabled)
                    .padding(10)
            }
            .background(palette.surface, in: RoundedRectangle(cornerRadius: DiscForgeRadius.small, style: .continuous))
        }
    }

    private var calculatorCard: some View {
        DFCard {
            Text("LBA / MSF / Byte / CHS Calculator").font(DiscForgeFont.titleMedium())
            HStack(alignment: .bottom, spacing: 8) {
                DFTextField(title: "LBA Sector", text: Binding(
                    get: { calcLbaInput },
                    set: { calcLbaInput = String($0.filter { $0.isNumber }.prefix(10)) }
                ), keyboard: .numberPad, monospaced: true)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach([512, 2048, 2352], id: \.self) { size in
                        DFChip(title: "\(size)B", selected: calcSectorSize == size) { calcSectorSize = size }
                    }
                }
            }
            Text(calcText).font(DiscForgeFont.mono(12))
        }
    }
}
