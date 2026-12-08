import SwiftUI

private enum CustomEditField { case capacity, sectors }

struct CapacityConfigScreen: View {
    @Environment(\.palette) private var palette

    let capacityConfig: DiscCapacityConfig
    let capacityStats: DiscCapacityStats
    let volumeLabel: String
    let onVolumeLabelChange: (String) -> Void
    let onUpdateCapacity: (@escaping (DiscCapacityConfig) -> DiscCapacityConfig) -> Void
    let onApplyCapacity: (DiscCapacityConfig, String) -> Void

    @State private var selectedUnit: CapacityUnit = .mb
    @State private var targetCategory: String = "CD"
    @State private var customInput: String = ""
    @State private var sectorInput: String = ""
    @State private var lastEditedField: CustomEditField = .capacity
    @State private var validationError: String? = nil
    @State private var labelDraft: String = ""

    private static let categoryOrder = ["CD", "DVD", "BD", "Custom"]

    private func formatBytesInUnit(_ bytes: Int, _ unit: CapacityUnit) -> String {
        if unit == .bytes { return String(bytes) }
        let exact = Double(bytes) / Double(unit.multiplierBytes)
        if exact.truncatingRemainder(dividingBy: 1.0) == 0 {
            return String(Int(exact))
        }
        return String(format: "%.2f", exact)
    }

    private func resolveCustomPreset(for category: String) -> DiscMediaPreset {
        switch category {
        case "CD": return capacityConfig.mediaPreset == .miniCd ? .miniCd : .customCd
        case "DVD": return capacityConfig.mediaPreset == .miniDvd ? .miniDvd : .customDvd
        case "BD": return .customBluray
        default: return .custom
        }
    }

    private func applyCustomAmount(_ rawValue: String, category: String) {
        let normalized = rawValue.replacingOccurrences(of: ",", with: ".")
        guard let parsed = Double(normalized), parsed > 0, parsed.isFinite else {
            validationError = "Enter a positive capacity value in \(selectedUnit.name)."
            return
        }
        let rawBytes = parsed * Double(selectedUnit.multiplierBytes)
        if rawBytes > 4.0e15 {
            validationError = "Capacity is too large."
            return
        }
        validationError = nil
        let minBytes = capacityConfig.sectorMode.userDataBytes * 32
        let bytes = Int(rawBytes.rounded()).coerceAtLeast(minBytes)
        let sectors = (bytes / capacityConfig.sectorMode.userDataBytes).coerceAtLeast(32)
        var next = capacityConfig
        next.mediaPreset = resolveCustomPreset(for: category)
        next.totalSectors = sectors
        sectorInput = String(sectors)
        onApplyCapacity(next, labelDraft)
    }

    private func applySectorCount(_ rawSectors: String, category: String) {
        guard let parsed = Int(rawSectors), parsed >= 32 else {
            validationError = "Sector count must be at least 32 sectors."
            return
        }
        if parsed > 4_000_000_000 {
            validationError = "Sector count is too large."
            return
        }
        validationError = nil
        var next = capacityConfig
        next.mediaPreset = resolveCustomPreset(for: category)
        next.totalSectors = parsed
        customInput = formatBytesInUnit(parsed * capacityConfig.sectorMode.userDataBytes, selectedUnit)
        onApplyCapacity(next, labelDraft)
    }

    private func applyPreset(_ preset: DiscMediaPreset) {
        targetCategory = preset.category
        lastEditedField = .capacity
        validationError = nil
        var next = capacityConfig
        next.mediaPreset = preset
        next.totalSectors = preset.defaultSectors
        next.sectorMode = preset.defaultSectorMode
        onApplyCapacity(next, labelDraft)
    }

    private func resetInputsFromConfig() {
        customInput = formatBytesInUnit(capacityConfig.totalUserCapacityBytes, selectedUnit)
        sectorInput = String(capacityConfig.totalSectors)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Optical Disc Capacity Configuration").font(DiscForgeFont.headlineSmall())

                    DiscCapacityMeterCard(stats: capacityStats, capacityConfig: capacityConfig)

                    DFTextField(title: "Disc Volume Label", text: Binding(
                        get: { labelDraft },
                        set: { labelDraft = $0; onVolumeLabelChange($0) }
                    ), autocapitalization: .characters)

                    customBuilder

                    Text("CD, DVD & Blu-ray Presets").font(DiscForgeFont.titleMedium())
                    ForEach(Self.categoryOrder, id: \.self) { category in
                        let presets = DiscMediaPreset.allCases.filter { $0.category == category }
                        if !presets.isEmpty {
                            Text(category == "BD" ? "Blu-ray (BD)" : category)
                                .font(DiscForgeFont.titleSmall())
                                .foregroundStyle(palette.primary)
                            ForEach(presets) { preset in
                                presetRow(preset)
                            }
                        }
                    }

                    Divider()
                    Text("Sector Geometry").font(DiscForgeFont.titleSmall())
                    ForEach(SectorMode.allCases) { mode in
                        let selected = capacityConfig.sectorMode == mode
                        Button {
                            onUpdateCapacity { var c = $0; c.sectorMode = mode; return c }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                                    .foregroundStyle(palette.primary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(mode.label).font(DiscForgeFont.titleSmall())
                                    DFCaption(text: mode.description)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(selected ? palette.secondaryContainer : palette.surfaceContainerLow,
                                        in: RoundedRectangle(cornerRadius: DiscForgeRadius.medium, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }

                    Divider()
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Full-Capacity Zero Padding").font(DiscForgeFont.titleSmall())
                            DFCaption(text: "Off by default so an empty or small project stays compact instead of writing a multi-gigabyte image.")
                        }
                        Toggle("", isOn: Binding(
                            get: { capacityConfig.fullCapacityPadding },
                            set: { pad in onUpdateCapacity { var c = $0; c.fullCapacityPadding = pad; return c } }
                        ))
                        .labelsHidden()
                        .accessibilityLabel("Full capacity zero padding")
                    }

                    DFCard(fill: \.surfaceContainerLow, spacing: 4, padding: 14) {
                        Text("Exact Telemetry").font(DiscForgeFont.titleSmall())
                        DFCaption(text: "Exact Capacity: \(capacityConfig.totalUserCapacityBytes) bytes", mono: true)
                        DFCaption(text: "Total Sectors: \(capacityConfig.totalSectors)", mono: true)
                        DFCaption(text: "User Data / Sector: \(capacityConfig.sectorMode.userDataBytes) bytes", mono: true)
                        DFCaption(text: "Physical Sector Size: \(capacityConfig.sectorMode.physicalSectorBytes) bytes", mono: true)
                        DFCaption(text: "Estimated Output Image: \(CapacityCalculator.formatBytes(bytes: capacityStats.estimatedImageBytes))", mono: true)
                    }
                }
                .padding(16)
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(capacityConfig.mediaPreset.displayName).font(DiscForgeFont.titleSmall())
                    DFCaption(
                        text: "\(CapacityCalculator.formatBytes(bytes: capacityConfig.totalUserCapacityBytes)) • \(capacityConfig.totalSectors) sectors",
                        mono: true
                    )
                }
                Spacer(minLength: 0)
                Button {
                    if lastEditedField == .sectors {
                        applySectorCount(sectorInput, category: targetCategory)
                    } else {
                        applyCustomAmount(customInput, category: targetCategory)
                    }
                } label: {
                    Label("Apply Changes", systemImage: "checkmark")
                        .font(DiscForgeFont.labelLarge())
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .foregroundStyle(palette.onPrimary)
                        .background(palette.primary, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(palette.surfaceContainer)
        }
        .background(palette.background)
        .onAppear {
            labelDraft = volumeLabel
            targetCategory = capacityConfig.mediaPreset.category
            resetInputsFromConfig()
        }
        .onChange(of: capacityConfig.totalSectors) { _, _ in
            lastEditedField = .capacity
            resetInputsFromConfig()
        }
        .onChange(of: capacityConfig.sectorMode) { _, _ in resetInputsFromConfig() }
        .onChange(of: capacityConfig.mediaPreset) { _, newValue in targetCategory = newValue.category }
        .onChange(of: volumeLabel) { _, newValue in
            if newValue != labelDraft { labelDraft = newValue }
        }
    }

    private var customBuilder: some View {
        DFCard(fill: \.surfaceContainerHigh, spacing: 10, padding: 14) {
            Text("Custom Capacity (CD, DVD, BD)").font(DiscForgeFont.titleMedium())
            DFCaption(text: "Choose the disc media class, enter any size or sector count, and tap Apply.")

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Self.categoryOrder, id: \.self) { cat in
                        filterChip(cat == "BD" ? "Blu-ray (BD)" : cat, selected: targetCategory == cat) {
                            targetCategory = cat
                            let preset = resolveCustomPreset(for: cat)
                            onUpdateCapacity { var c = $0; c.mediaPreset = preset; return c }
                        }
                    }
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(CapacityUnit.allCases) { unit in
                        filterChip(unit.label, selected: selectedUnit == unit) {
                            selectedUnit = unit
                            let activeSectors = Int(sectorInput) ?? capacityConfig.totalSectors
                            customInput = formatBytesInUnit(activeSectors * capacityConfig.sectorMode.userDataBytes, unit)
                        }
                    }
                }
            }

            HStack(alignment: .bottom, spacing: 8) {
                DFTextField(title: "Capacity (\(selectedUnit.name))", text: Binding(
                    get: { customInput },
                    set: { input in
                        let filtered = input.filter { $0.isNumber || $0 == "." || $0 == "," }
                        customInput = filtered
                        lastEditedField = .capacity
                        validationError = nil
                        let normalized = filtered.replacingOccurrences(of: ",", with: ".")
                        if let parsed = Double(normalized), parsed > 0, parsed.isFinite, parsed < 4.0e15 {
                            let estBytes = Int((parsed * Double(selectedUnit.multiplierBytes)).rounded())
                            let estSectors = (estBytes / capacityConfig.sectorMode.userDataBytes).coerceAtLeast(32)
                            sectorInput = String(estSectors)
                        }
                    }
                ), keyboard: .decimalPad, monospaced: true)
                Button {
                    applyCustomAmount(customInput, category: targetCategory)
                } label: {
                    Label("Apply", systemImage: "checkmark")
                        .font(DiscForgeFont.labelLarge())
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .foregroundStyle(palette.onPrimary)
                        .background(palette.primary, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            HStack(alignment: .bottom, spacing: 8) {
                DFTextField(title: "Total Sector Count", text: Binding(
                    get: { sectorInput },
                    set: { input in
                        let filtered = String(input.filter { $0.isNumber }.prefix(12))
                        sectorInput = filtered
                        lastEditedField = .sectors
                        validationError = nil
                        if let sec = Int(filtered), sec > 0, sec < 4_000_000_000 {
                            customInput = formatBytesInUnit(sec * capacityConfig.sectorMode.userDataBytes, selectedUnit)
                        }
                    }
                ), keyboard: .numberPad, monospaced: true)
                Button {
                    applySectorCount(sectorInput, category: targetCategory)
                } label: {
                    Text("Apply Sectors")
                        .font(DiscForgeFont.labelLarge())
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .foregroundStyle(palette.onSecondaryContainer)
                        .background(palette.secondaryContainer, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            if let err = validationError {
                Text(err)
                    .font(DiscForgeFont.bodySmall())
                    .foregroundStyle(palette.error)
            }
        }
    }

    private func filterChip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(DiscForgeFont.labelMedium())
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .foregroundStyle(selected ? palette.onSecondaryContainer : palette.onSurfaceVariant)
                .background(selected ? palette.secondaryContainer : Color.clear, in: Capsule())
                .overlay(Capsule().stroke(palette.outline, lineWidth: selected ? 0 : 1))
        }
        .buttonStyle(.plain)
    }

    private func presetRow(_ preset: DiscMediaPreset) -> some View {
        let selected = capacityConfig.mediaPreset == preset
        return Button {
            applyPreset(preset)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(palette.primary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(preset.displayName).font(DiscForgeFont.titleSmall())
                    DFCaption(
                        text: "\(preset.defaultSectors) sectors • \(CapacityCalculator.formatBytes(bytes: preset.defaultSectors * preset.defaultSectorMode.userDataBytes))",
                        mono: true
                    )
                }
                Spacer(minLength: 0)
                Image(systemName: "opticaldisc")
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? palette.primaryContainer : palette.surfaceContainer,
                        in: RoundedRectangle(cornerRadius: DiscForgeRadius.medium, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
