import SwiftUI

struct TemplatesScreen: View {
    @Environment(\.palette) private var palette

    let activeTemplateId: DiscTemplateId?
    let preserveLegacyVcdFiles: Bool
    let onToggleLegacyVcd: (Bool) -> Void
    let onSelectTemplate: (DiscTemplateSpec) -> Void

    @State private var selectedCategory: DiscTemplateCategory? = nil

    private var filtered: [DiscTemplateSpec] {
        guard let cat = selectedCategory else { return TemplateRepository.allTemplates }
        return TemplateRepository.allTemplates.filter { $0.category == cat }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                Text("Optical Disc Templates").font(DiscForgeFont.headlineSmall())
                DFCaption(text: "Select a pre-configured CD, Audio CD (.BIN/.CUE), VCD/SVCD, DVD-Video, Bootable, or Blu-ray layout.")

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        chip("All (\(TemplateRepository.allTemplates.count))", selected: selectedCategory == nil) {
                            selectedCategory = nil
                        }
                        ForEach(DiscTemplateCategory.allCases) { cat in
                            chip(cat.label, selected: selectedCategory == cat) { selectedCategory = cat }
                        }
                    }
                }

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("VCD Archive: Preserve Legacy Autorun Files").font(DiscForgeFont.titleSmall())
                        DFCaption(text: "Keep AUTORUN.INF, VCD_PLAY.EXE, and desktop.ini from the VCD starter ZIP (non-executable).")
                    }
                    Toggle("", isOn: Binding(get: { preserveLegacyVcdFiles }, set: onToggleLegacyVcd))
                        .labelsHidden()
                        .accessibilityLabel("Preserve legacy VCD autorun files")
                }
                .padding(14)
                .background(palette.surfaceContainerLow, in: RoundedRectangle(cornerRadius: DiscForgeRadius.medium, style: .continuous))

                ForEach(filtered) { tpl in
                    templateCard(tpl)
                }
            }
            .padding(16)
        }
        .background(palette.background)
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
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

    private func templateCard(_ tpl: DiscTemplateSpec) -> some View {
        let isActive = tpl.id == activeTemplateId
        return Button {
            onSelectTemplate(tpl)
        } label: {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: Self.icon(for: tpl.id))
                    .font(.system(size: 24))
                    .foregroundStyle(palette.onSecondaryContainer)
                    .frame(width: 52, height: 52)
                    .background(palette.secondaryContainer, in: RoundedRectangle(cornerRadius: DiscForgeRadius.medium, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(tpl.title).font(DiscForgeFont.titleMedium())
                        Spacer(minLength: 0)
                        if isActive {
                            Text("Active")
                                .font(DiscForgeFont.labelMedium())
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(palette.surface, in: Capsule())
                        }
                    }
                    Text(tpl.subtitle)
                        .font(DiscForgeFont.labelSmall())
                        .foregroundStyle(palette.primary)
                    Text(tpl.description)
                        .font(DiscForgeFont.bodySmall())
                        .multilineTextAlignment(.leading)
                    if let note = tpl.complianceNote {
                        Text(note)
                            .font(DiscForgeFont.labelSmall())
                            .multilineTextAlignment(.leading)
                            .foregroundStyle(palette.onTertiaryContainer)
                            .padding(8)
                            .background(palette.tertiaryContainer.opacity(0.6), in: RoundedRectangle(cornerRadius: DiscForgeRadius.small, style: .continuous))
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isActive ? palette.primaryContainer : palette.surfaceContainer,
                        in: RoundedRectangle(cornerRadius: DiscForgeRadius.medium, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("template_\(tpl.id.rawValue.lowercased())")
    }

    private static func icon(for id: DiscTemplateId) -> String {
        switch id {
        case .blankDataCd, .blankCdRom, .blankDvd: return "opticaldisc"
        case .vcd20, .svcd, .dvdVideo: return "film"
        case .audioCd: return "waveform"
        case .audioDataCd: return "music.note.list"
        case .bootableDvd, .bootableDataCd, .bootableDataDvd, .recoveryDisc: return "cpu"
        case .softwareInstallDisc: return "desktopcomputer"
        case .blurayDataDisc: return "tv"
        case .dvdDataDisc, .mixedDataDisc: return "externaldrive"
        }
    }
}
