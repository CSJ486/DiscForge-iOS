import SwiftUI
import UniformTypeIdentifiers

struct FloppyCreatorScreen: View {
    @Environment(\.palette) private var palette
    @ObservedObject var viewModel: DiscForgeViewModel
    let onAttachedToBoot: () -> Void

    @State private var selectedPreset: FloppyPreset = .floppy144M
    @State private var customTracks = "80"
    @State private var customHeads = "2"
    @State private var customSpt = "18"
    @State private var volumeLabel = "BOOTDISK"
    @State private var oemName = "MSDOS5.0"
    @State private var writeBootPromptStub = true
    @State private var showFilePicker = false

    private var tracks: Int { Int(customTracks) ?? 80 }
    private var heads: Int { Int(customHeads) ?? 2 }
    private var spt: Int { Int(customSpt) ?? 18 }

    private var geom: FloppyGeometry {
        FloppyDiskEngine.geometryFromPreset(preset: selectedPreset, customTracks: tracks, customHeads: heads, customSpt: spt)
    }

    private var usedBytes: Int {
        viewModel.floppyFiles.reduce(0) { $0 + $1.source.sizeBytes }
    }

    var body: some View {
        let geometry = geom
        let fits = usedBytes <= geometry.totalBytes

        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Floppy Disk Creator (FAT12 .img / .ima)").font(DiscForgeFont.headlineSmall())
                DFCaption(text: "Build blank or file-populated FAT12 floppy disk images for MS-DOS, Windows 9x/ME, VMs, or 1-tap El Torito CD/DVD booting.")

                if let msg = viewModel.floppyStatus {
                    Text(msg)
                        .font(DiscForgeFont.bodySmall())
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.secondaryContainer, in: RoundedRectangle(cornerRadius: DiscForgeRadius.medium, style: .continuous))
                }

                DFCard(spacing: 8) {
                    Text("Floppy Capacity Preset").font(DiscForgeFont.titleMedium())
                    ForEach(FloppyPreset.allCases) { preset in
                        let bootNote = preset.bootEmulation != nil ? " • El Torito Bootable" : ""
                        DFRadioRow(
                            title: preset.label,
                            subtitle: "\(preset.tracks)C / \(preset.heads)H / \(preset.sectorsPerTrack) SPT • \(preset.totalBytes / 1024) KB (\(preset.totalSectors) sectors)\(bootNote)",
                            selected: selectedPreset == preset,
                            mono: true
                        ) { selectedPreset = preset }
                    }
                }

                if selectedPreset == .custom {
                    HStack(spacing: 8) {
                        DFTextField(title: "Tracks", text: Binding(
                            get: { customTracks },
                            set: { customTracks = String($0.filter { $0.isNumber }.prefix(3)) }
                        ), keyboard: .numberPad, monospaced: true)
                        DFTextField(title: "Heads (1-2)", text: Binding(
                            get: { customHeads },
                            set: { customHeads = String($0.filter { $0.isNumber }.prefix(1)) }
                        ), keyboard: .numberPad, monospaced: true)
                        DFTextField(title: "SPT", text: Binding(
                            get: { customSpt },
                            set: { customSpt = String($0.filter { $0.isNumber }.prefix(2)) }
                        ), keyboard: .numberPad, monospaced: true)
                    }
                }

                DFCard {
                    Text("FAT12 Volume Parameters").font(DiscForgeFont.titleMedium())
                    HStack(spacing: 8) {
                        DFTextField(title: "Volume Label (11 chars)", text: Binding(
                            get: { volumeLabel },
                            set: { volumeLabel = String($0.uppercased().prefix(11)) }
                        ), autocapitalization: .characters)
                        DFTextField(title: "OEM ID (8 chars)", text: Binding(
                            get: { oemName },
                            set: { oemName = String($0.prefix(8)) }
                        ))
                    }
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Write 0x55AA Boot Sector & Prompt Stub").font(DiscForgeFont.bodyMedium())
                            DFCaption(text: "Embeds valid DOS BPB geometry & real-mode reboot stub at 0x7C00.", mono: true)
                        }
                        Toggle("", isOn: $writeBootPromptStub)
                            .labelsHidden()
                            .accessibilityLabel("Write boot sector and prompt stub")
                    }
                    Text("Geometry Summary: \(CapacityCalculator.formatBytes(bytes: geometry.totalBytes)) (\(geometry.totalSectors) x 512B sectors) • Used by files: \(CapacityCalculator.formatBytes(bytes: usedBytes))")
                        .font(DiscForgeFont.labelMedium())
                        .foregroundStyle(fits ? palette.primary : palette.error)
                    if !fits {
                        Text("Selected files do not fit on this floppy preset.")
                            .font(DiscForgeFont.bodySmall())
                            .foregroundStyle(palette.error)
                    }
                }

                DFCard(spacing: 8) {
                    HStack {
                        Text("Optional Files in Floppy Root (\(viewModel.floppyFiles.count))").font(DiscForgeFont.titleMedium())
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: 8) {
                        if !viewModel.floppyFiles.isEmpty {
                            DFSecondaryButton(title: "Clear") { viewModel.clearFloppyFiles() }
                        }
                        DFSecondaryButton(title: "Add Files", systemImage: "plus") { showFilePicker = true }
                    }
                    if viewModel.floppyFiles.isEmpty {
                        DFCaption(text: "Leave empty to generate a clean blank formatted FAT12 floppy (.img/.ima), or add DOS system/driver files.")
                    } else {
                        ForEach(Array(viewModel.floppyFiles.enumerated()), id: \.offset) { idx, file in
                            HStack {
                                Text("\(file.name) (\(CapacityCalculator.formatBytes(bytes: file.source.sizeBytes)))")
                                    .font(DiscForgeFont.bodySmall())
                                Spacer(minLength: 0)
                                Button {
                                    viewModel.removeFloppyFile(at: idx)
                                } label: {
                                    Image(systemName: "trash").foregroundStyle(palette.error)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove \(file.name)")
                            }
                        }
                    }
                }

                DFExportButton(title: "Build & Export Floppy Image (.img)", systemImage: "square.and.arrow.down", enabled: fits) { folder in
                    viewModel.exportFloppyImg(
                        preset: selectedPreset,
                        tracks: tracks,
                        heads: heads,
                        spt: spt,
                        volumeLabel: volumeLabel,
                        oemName: oemName,
                        writeBootStub: writeBootPromptStub,
                        folder: folder
                    )
                }

                if let bootEmu = selectedPreset.bootEmulation {
                    DFSecondaryButton(
                        title: "Build & Attach as El Torito Boot Image (\(bootEmu.label))",
                        systemImage: "opticaldisc",
                        enabled: fits
                    ) {
                        viewModel.buildAndAttachFloppyToElTorito(
                            preset: selectedPreset,
                            tracks: tracks,
                            heads: heads,
                            spt: spt,
                            volumeLabel: volumeLabel,
                            oemName: oemName,
                            writeBootStub: writeBootPromptStub,
                            onAttached: onAttachedToBoot
                        )
                    }
                }
            }
            .padding(16)
        }
        .background(palette.background)
        .fileImporter(isPresented: $showFilePicker, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result, !urls.isEmpty {
                viewModel.addFloppyFiles(urls)
            }
        }
    }
}
