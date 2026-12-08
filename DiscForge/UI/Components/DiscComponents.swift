import SwiftUI
import UniformTypeIdentifiers

// MARK: - Generic building blocks

/// Rounded surface container (Material "Card").
struct DFCard<Content: View>: View {
    @Environment(\.palette) private var palette
    var fill: KeyPath<DiscForgePalette, Color> = \.surfaceContainer
    var spacing: CGFloat = 10
    var padding: CGFloat = 16
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            content()
        }
        .padding(padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette[keyPath: fill], in: RoundedRectangle(cornerRadius: DiscForgeRadius.medium, style: .continuous))
    }
}

/// Section title used inside screens.
struct DFSectionTitle: View {
    @Environment(\.palette) private var palette
    let text: String
    var systemImage: String? = nil

    var body: some View {
        HStack(spacing: 8) {
            if let systemImage = systemImage {
                Image(systemName: systemImage).foregroundStyle(palette.primary)
            }
            Text(text)
                .font(DiscForgeFont.titleMedium())
                .foregroundStyle(palette.onSurface)
        }
    }
}

/// Muted caption text.
struct DFCaption: View {
    @Environment(\.palette) private var palette
    let text: String
    var mono = false

    var body: some View {
        Text(text)
            .font(mono ? DiscForgeFont.labelSmall() : DiscForgeFont.bodySmall())
            .foregroundStyle(palette.onSurfaceVariant)
    }
}

/// Labelled single-line text field.
struct DFTextField: View {
    @Environment(\.palette) private var palette
    let title: String
    @Binding var text: String
    var placeholder: String = ""
    var keyboard: UIKeyboardType = .default
    var monospaced = false
    var autocapitalization: TextInputAutocapitalization = .never

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(DiscForgeFont.labelMedium())
                .foregroundStyle(palette.onSurfaceVariant)
            TextField(placeholder.isEmpty ? title : placeholder, text: $text)
                .font(monospaced ? DiscForgeFont.mono(14) : DiscForgeFont.bodyMedium())
                .keyboardType(keyboard)
                .textInputAutocapitalization(autocapitalization)
                .autocorrectionDisabled()
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(palette.surfaceVariant, in: RoundedRectangle(cornerRadius: DiscForgeRadius.small, style: .continuous))
        }
    }
}

/// Integer text field bound to an `Int`.
struct DFIntField: View {
    let title: String
    @Binding var value: Int
    @State private var text: String = ""
    @FocusState private var focused: Bool

    var body: some View {
        DFTextField(title: title, text: Binding(
            get: { focused ? text : String(value) },
            set: { newText in
                text = newText
                if let parsed = Int(newText.trimmingCharacters(in: .whitespaces)) { value = parsed }
            }
        ), keyboard: .numberPad, monospaced: true)
        .focused($focused)
        .onChange(of: focused) { _, isFocused in
            if isFocused { text = String(value) }
        }
    }
}

/// Filled primary action button.
struct DFPrimaryButton: View {
    @Environment(\.palette) private var palette
    let title: String
    var systemImage: String? = nil
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let systemImage = systemImage { Image(systemName: systemImage) }
                Text(title).font(DiscForgeFont.labelLarge())
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .foregroundStyle(palette.onPrimary)
            .background(enabled ? palette.primary : palette.primary.opacity(0.35), in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

/// Outlined secondary action button.
struct DFSecondaryButton: View {
    @Environment(\.palette) private var palette
    let title: String
    var systemImage: String? = nil
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let systemImage = systemImage { Image(systemName: systemImage) }
                Text(title).font(DiscForgeFont.labelLarge())
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .foregroundStyle(enabled ? palette.primary : palette.onSurfaceVariant)
            .overlay(Capsule().stroke(palette.outline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

/// Status banner shown at the top of screens.
struct DFStatusBanner: View {
    @Environment(\.palette) private var palette
    let message: String
    var onDismiss: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle.fill").foregroundStyle(palette.primary)
            Text(message)
                .font(DiscForgeFont.bodySmall())
                .foregroundStyle(palette.onPrimaryContainer)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let onDismiss = onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark").foregroundStyle(palette.onPrimaryContainer)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss message")
            }
        }
        .padding(12)
        .background(palette.primaryContainer, in: RoundedRectangle(cornerRadius: DiscForgeRadius.small, style: .continuous))
    }
}

/// Simple key/value row.
struct DFInfoRow: View {
    @Environment(\.palette) private var palette
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .top) {
            Text(label)
                .font(DiscForgeFont.labelMedium())
                .foregroundStyle(palette.onSurfaceVariant)
            Spacer(minLength: 12)
            Text(value)
                .font(DiscForgeFont.bodySmall())
                .multilineTextAlignment(.trailing)
                .foregroundStyle(palette.onSurface)
        }
    }
}

/// Dimmed overlay shown while background work runs.
struct DFProcessingOverlay: View {
    @Environment(\.palette) private var palette
    let message: String

    var body: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            VStack(spacing: 14) {
                ProgressView()
                Text(message)
                    .font(DiscForgeFont.bodyMedium())
                    .multilineTextAlignment(.center)
                    .foregroundStyle(palette.onSurface)
            }
            .padding(24)
            .frame(maxWidth: 320)
            .background(palette.surfaceContainerHigh, in: RoundedRectangle(cornerRadius: DiscForgeRadius.large, style: .continuous))
        }
        .transition(.opacity)
    }
}

// MARK: - Capacity meter

struct DiscCapacityMeterCard: View {
    @Environment(\.palette) private var palette
    let stats: DiscCapacityStats
    let capacityConfig: DiscCapacityConfig

    private var barColor: Color {
        if stats.exceedsCapacity { return palette.error }
        if stats.percentConsumed > 85 { return palette.warning }
        return palette.primary
    }

    var body: some View {
        DFCard {
            HStack {
                HStack(spacing: 8) {
                    Image(systemName: "opticaldisc").foregroundStyle(barColor)
                    Text(capacityConfig.mediaPreset.displayName).font(DiscForgeFont.titleSmall())
                }
                Spacer()
                Text(String(format: "%.1f%%", Double(stats.percentConsumed)))
                    .font(DiscForgeFont.labelLarge())
                    .foregroundStyle(barColor)
            }

            ProgressView(value: Double((stats.percentConsumed / 100).coerceIn(0, 1)))
                .tint(barColor)
                .scaleEffect(x: 1, y: 2, anchor: .center)
                .padding(.vertical, 3)

            HStack(alignment: .top) {
                MetricMiniLabel(title: "Payload", value: CapacityCalculator.formatBytes(bytes: stats.usedDataBytes))
                Spacer()
                MetricMiniLabel(title: "Metadata", value: CapacityCalculator.formatBytes(bytes: stats.metadataOverheadBytes))
                Spacer()
                MetricMiniLabel(title: "Available", value: CapacityCalculator.formatBytes(bytes: stats.availableCapacityBytes))
                Spacer()
                MetricMiniLabel(
                    title: capacityConfig.fullCapacityPadding ? "Padded Image" : "Est. Image",
                    value: CapacityCalculator.formatBytes(bytes: stats.estimatedImageBytes)
                )
            }

            HStack {
                DFCaption(text: "\(stats.fileCount) files • \(stats.folderCount) folders", mono: true)
                Spacer()
                DFCaption(
                    text: "\(stats.totalSectorsRequired) / \(stats.discTotalSectors) sectors (\(capacityConfig.sectorMode.userDataBytes) B)",
                    mono: true
                )
            }

            if stats.exceedsCapacity {
                Text("Payload exceeds selected disc capacity. Switch to DVD/Blu-ray or Custom Capacity.")
                    .font(DiscForgeFont.bodySmall())
                    .foregroundStyle(palette.error)
            }
        }
    }
}

private struct MetricMiniLabel: View {
    @Environment(\.palette) private var palette
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(DiscForgeFont.labelSmall())
                .foregroundStyle(palette.onSurfaceVariant)
            Text(value)
                .font(DiscForgeFont.bodySmall())
                .fontWeight(.semibold)
        }
    }
}

// MARK: - Build progress

struct ImageBuildProgressSheet: View {
    @Environment(\.palette) private var palette
    let progress: ImageCreationProgress
    let onCancel: () -> Void
    let onDismiss: () -> Void
    var onMinimize: (() -> Void)? = nil

    private var isFinished: Bool {
        progress.isCompleted || progress.isCancelled || progress.errorMessage != nil
    }

    private var statusIcon: String {
        if progress.errorMessage != nil { return "exclamationmark.circle.fill" }
        if progress.isCompleted { return "checkmark.circle.fill" }
        if progress.isCancelled { return "xmark.circle.fill" }
        return "opticaldisc"
    }

    private var statusColor: Color {
        if progress.errorMessage != nil { return palette.error }
        if progress.isCompleted { return palette.success }
        if progress.isCancelled { return palette.warning }
        return palette.primary
    }

    private var title: String {
        if progress.errorMessage != nil { return "Image Build Failed" }
        if progress.isCompleted { return "Image Created" }
        if progress.isCancelled { return "Build Cancelled" }
        return "Mastering Optical Image"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: statusIcon)
                    .font(.system(size: 26))
                    .foregroundStyle(statusColor)
                    .accessibilityLabel("Build status")
                Text(title).font(DiscForgeFont.titleLarge())
            }

            Text(progress.errorMessage ?? progress.currentOperation)
                .font(DiscForgeFont.bodyMedium())
                .foregroundStyle(progress.errorMessage != nil ? palette.error : palette.onSurface)

            if !isFinished || progress.isCompleted {
                ProgressView(value: Double(progress.isCompleted ? 1 : progress.percentage))
                    .scaleEffect(x: 1, y: 2.2, anchor: .center)
                    .padding(.vertical, 4)
                HStack {
                    Text("\(Int(progress.percentage * 100))%").font(DiscForgeFont.labelLarge())
                    Spacer()
                    Text("\(CapacityCalculator.formatBytes(bytes: progress.bytesWritten)) / \(CapacityCalculator.formatBytes(bytes: progress.totalBytes))")
                        .font(DiscForgeFont.labelSmall())
                }
                DFCaption(text: "Sectors: \(progress.sectorsWritten) / \(progress.totalSectors)", mono: true)
                if !progress.currentFilename.isBlank {
                    Text("Item: \(progress.currentFilename)")
                        .font(DiscForgeFont.bodySmall())
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .foregroundStyle(palette.onSurfaceVariant)
                }
                if !isFinished {
                    Text("Keep DiscForge open while mastering. iOS may pause work shortly after the app goes to the background; a notification is sent when the image is ready.")
                        .font(DiscForgeFont.labelSmall())
                        .foregroundStyle(palette.primary)
                }
            }

            Spacer(minLength: 0)

            HStack(spacing: 10) {
                if !isFinished {
                    if let onMinimize = onMinimize {
                        DFSecondaryButton(title: "Hide", action: onMinimize)
                    }
                    DFSecondaryButton(title: "Cancel", action: onCancel)
                } else {
                    DFPrimaryButton(title: "Done", action: onDismiss)
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.surfaceContainerHigh.ignoresSafeArea())
        .interactiveDismissDisabled(!isFinished)
    }
}

// MARK: - File conflict dialog

struct FileConflictSheet: View {
    @Environment(\.palette) private var palette
    let prompt: FileConflictPrompt
    let onDecision: (FileConflictAction, Bool) -> Void
    @State private var applyToAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(palette.warning)
                Text("File Already Exists").font(DiscForgeFont.titleLarge())
            }
            Text(prompt.detailMessage).font(DiscForgeFont.bodyMedium())
            DFInfoRow(label: "Name", value: prompt.filename)
            DFInfoRow(label: "Location", value: prompt.targetLocation)

            if prompt.remainingConflictCount > 0 {
                Toggle(isOn: $applyToAll) {
                    Text("Apply to all remaining conflicts (\(prompt.remainingConflictCount))")
                        .font(DiscForgeFont.bodySmall())
                }
            }

            Spacer(minLength: 0)

            VStack(spacing: 10) {
                DFPrimaryButton(title: "Overwrite") { onDecision(.overwrite, applyToAll) }
                DFSecondaryButton(title: "Keep Both (Copy)") { onDecision(.copy, applyToAll) }
                DFSecondaryButton(title: "Cancel") { onDecision(.cancel, applyToAll) }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.surfaceContainerHigh.ignoresSafeArea())
        .interactiveDismissDisabled(true)
    }
}

// MARK: - Chips, radio rows and export helpers

/// Selectable capsule chip (Material "FilterChip").
struct DFChip: View {
    @Environment(\.palette) private var palette
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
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
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Radio-style selectable card row.
struct DFRadioRow<Trailing: View>: View {
    @Environment(\.palette) private var palette
    let title: String
    let subtitle: String
    let selected: Bool
    var selectedFill: KeyPath<DiscForgePalette, Color> = \.primaryContainer
    var idleFill: KeyPath<DiscForgePalette, Color> = \.surfaceContainerHigh
    var enabled = true
    var mono = false
    @ViewBuilder var trailing: () -> Trailing
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(palette.primary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(DiscForgeFont.titleSmall())
                    Text(subtitle)
                        .font(mono ? DiscForgeFont.labelSmall() : DiscForgeFont.bodySmall())
                        .foregroundStyle(palette.onSurfaceVariant)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                trailing()
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette[keyPath: selected ? selectedFill : idleFill],
                        in: RoundedRectangle(cornerRadius: DiscForgeRadius.medium, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

extension DFRadioRow where Trailing == EmptyView {
    init(
        title: String,
        subtitle: String,
        selected: Bool,
        selectedFill: KeyPath<DiscForgePalette, Color> = \.primaryContainer,
        idleFill: KeyPath<DiscForgePalette, Color> = \.surfaceContainerHigh,
        enabled: Bool = true,
        mono: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.selected = selected
        self.selectedFill = selectedFill
        self.idleFill = idleFill
        self.enabled = enabled
        self.mono = mono
        self.trailing = { EmptyView() }
        self.action = action
    }
}

/// Button that lets the user pick where an exported file goes: the app's own Files folder or any folder.
struct DFExportButton: View {
    @Environment(\.palette) private var palette
    let title: String
    var systemImage: String = "square.and.arrow.down"
    var enabled = true
    var prominent = true
    let onExport: (URL?) -> Void
    @State private var showPicker = false

    var body: some View {
        Menu {
            Button {
                onExport(nil)
            } label: {
                Label("Save in DiscForge folder (Files app)", systemImage: "folder")
            }
            Button {
                showPicker = true
            } label: {
                Label("Choose folder...", systemImage: "folder.badge.plus")
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                Text(title).font(DiscForgeFont.labelLarge()).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .foregroundStyle(prominent ? palette.onPrimary : palette.primary)
            .background(prominent ? (enabled ? palette.primary : palette.primary.opacity(0.35)) : Color.clear, in: Capsule())
            .overlay(Capsule().stroke(palette.outline, lineWidth: prominent ? 0 : 1))
        }
        .disabled(!enabled)
        .fileImporter(isPresented: $showPicker, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                onExport(url)
            }
        }
    }
}

/// Asks where an export should go (the app's Files folder or a picked folder), then reports the choice.
private struct ExportDestinationModifier: ViewModifier {
    @Binding var isPresented: Bool
    let onExport: (URL?) -> Void
    @State private var showPicker = false

    func body(content: Content) -> some View {
        content
            .confirmationDialog("Save to", isPresented: $isPresented, titleVisibility: .visible) {
                Button("DiscForge folder (Files app)") { onExport(nil) }
                Button("Choose folder...") { showPicker = true }
                Button("Cancel", role: .cancel) {}
            }
            .fileImporter(isPresented: $showPicker, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
                if case .success(let urls) = result, let url = urls.first {
                    onExport(url)
                }
            }
    }
}

extension View {
    func exportDestinationDialog(isPresented: Binding<Bool>, onExport: @escaping (URL?) -> Void) -> some View {
        modifier(ExportDestinationModifier(isPresented: isPresented, onExport: onExport))
    }
}
