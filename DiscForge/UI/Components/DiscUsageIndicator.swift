import SwiftUI

/// Animated capacity gauge: total file sizes against the target disc (CD, DVD, Blu-ray or custom).
struct DiscUsageIndicator: View {
    @Environment(\.palette) private var palette

    let usedFileBytes: Int
    let totalCapacityBytes: Int
    let targetCapacityLabel: String
    let targetCategory: String
    var metadataOverheadBytes: Int = 0
    var estimatedImageBytes: Int? = nil
    var fileCount: Int = 0
    var folderCount: Int = 0
    var sectorSummary: String? = nil
    var exceedsCapacity: Bool? = nil
    var onChangeCapacityClick: (() -> Void)? = nil

    private var safeTotal: Int { max(totalCapacityBytes, 1) }
    private var effectiveUsed: Int { max(usedFileBytes, 0) + max(metadataOverheadBytes, 0) }
    private var rawPercent: Double { Double(effectiveUsed) / Double(safeTotal) * 100.0 }
    private var isOverCapacity: Bool { (exceedsCapacity ?? false) || effectiveUsed > totalCapacityBytes }
    private var remainingBytes: Int { max(totalCapacityBytes - effectiveUsed, 0) }
    private var overageBytes: Int { max(effectiveUsed - totalCapacityBytes, 0) }

    private var statusColor: Color {
        if isOverCapacity { return palette.error }
        if rawPercent >= 85 { return palette.warning }
        return palette.primary
    }

    private var percentText: String {
        let shown = (isOverCapacity && rawPercent > 100) ? rawPercent : min(max(rawPercent, 0), 100)
        return String(format: "%.1f%%", shown)
    }

    private var infoText: String {
        var parts = [String]()
        if fileCount > 0 || folderCount > 0 {
            parts.append("\(fileCount) files • \(folderCount) folders")
        }
        if let summary = sectorSummary, !summary.isBlank {
            parts.append(summary)
        }
        return parts.joined(separator: " • ")
    }

    var body: some View {
        DFCard {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "opticaldisc")
                        .font(.system(size: 20))
                        .foregroundStyle(statusColor)
                        .accessibilityLabel("Target optical disc capacity")
                    VStack(alignment: .leading, spacing: 1) {
                        Text(targetCapacityLabel)
                            .font(DiscForgeFont.titleSmall())
                            .lineLimit(1)
                        Text("Target Media: \(targetCategory) • \(CapacityCalculator.formatBytes(bytes: totalCapacityBytes))")
                            .font(DiscForgeFont.labelSmall())
                            .foregroundStyle(palette.onSurfaceVariant)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Text(targetCategory == "BD" ? "Blu-ray" : targetCategory.uppercased())
                    .font(DiscForgeFont.labelSmall())
                    .fontWeight(.bold)
                    .foregroundStyle(statusColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(statusColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                Text(percentText)
                    .font(DiscForgeFont.labelLarge())
                    .fontWeight(.bold)
                    .foregroundStyle(statusColor)
            }

            ProgressView(value: min(max(rawPercent / 100.0, 0), 1))
                .tint(statusColor)
                .scaleEffect(x: 1, y: 2.4, anchor: .center)
                .padding(.vertical, 4)
                .animation(.spring(response: 0.5, dampingFraction: 0.85), value: rawPercent)

            HStack(alignment: .top) {
                UsageMetricColumn(title: "Files Added", value: CapacityCalculator.formatBytes(bytes: usedFileBytes))
                if metadataOverheadBytes > 0 {
                    Spacer()
                    UsageMetricColumn(title: "FS Overhead", value: CapacityCalculator.formatBytes(bytes: metadataOverheadBytes))
                }
                Spacer()
                UsageMetricColumn(
                    title: isOverCapacity ? "Over Limit" : "Remaining",
                    value: isOverCapacity
                        ? "-\(CapacityCalculator.formatBytes(bytes: overageBytes))"
                        : CapacityCalculator.formatBytes(bytes: remainingBytes),
                    valueColor: isOverCapacity ? palette.error : palette.success
                )
                Spacer()
                UsageMetricColumn(
                    title: estimatedImageBytes != nil ? "Est. Image" : "Capacity",
                    value: CapacityCalculator.formatBytes(bytes: estimatedImageBytes ?? totalCapacityBytes)
                )
            }

            HStack(alignment: .center) {
                if infoText.isEmpty {
                    Spacer()
                } else {
                    DFCaption(text: infoText, mono: true)
                    Spacer(minLength: 8)
                }
                if let action = onChangeCapacityClick {
                    Button(action: action) {
                        Label("Target Disc", systemImage: "slider.horizontal.3")
                            .font(DiscForgeFont.labelMedium())
                    }
                    .buttonStyle(.borderless)
                    .frame(minHeight: 44)
                }
            }

            if isOverCapacity {
                Text("Payload exceeds \(targetCategory) capacity by \(CapacityCalculator.formatBytes(bytes: overageBytes)). Switch to a larger disc type or Custom Capacity.")
                    .font(DiscForgeFont.bodySmall())
                    .foregroundStyle(palette.error)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.error.opacity(0.12), in: RoundedRectangle(cornerRadius: DiscForgeRadius.small, style: .continuous))
            }
        }
    }

    /// Convenience initialiser bound to the authoring capacity stats and configuration.
    init(
        stats: DiscCapacityStats,
        capacityConfig: DiscCapacityConfig,
        onChangeCapacityClick: (() -> Void)? = nil
    ) {
        self.usedFileBytes = stats.usedDataBytes
        self.totalCapacityBytes = stats.totalCapacityBytes
        self.targetCapacityLabel = capacityConfig.mediaPreset.displayName
        self.targetCategory = capacityConfig.mediaPreset.category
        self.metadataOverheadBytes = stats.metadataOverheadBytes
        self.estimatedImageBytes = stats.estimatedImageBytes
        self.fileCount = stats.fileCount
        self.folderCount = stats.folderCount
        self.sectorSummary = "\(stats.totalSectorsRequired) / \(stats.discTotalSectors) sectors (\(capacityConfig.sectorMode.userDataBytes) B)"
        self.exceedsCapacity = stats.exceedsCapacity
        self.onChangeCapacityClick = onChangeCapacityClick
    }

    init(
        usedFileBytes: Int,
        totalCapacityBytes: Int,
        targetCapacityLabel: String,
        targetCategory: String,
        metadataOverheadBytes: Int = 0,
        estimatedImageBytes: Int? = nil,
        fileCount: Int = 0,
        folderCount: Int = 0,
        sectorSummary: String? = nil,
        exceedsCapacity: Bool? = nil,
        onChangeCapacityClick: (() -> Void)? = nil
    ) {
        self.usedFileBytes = usedFileBytes
        self.totalCapacityBytes = totalCapacityBytes
        self.targetCapacityLabel = targetCapacityLabel
        self.targetCategory = targetCategory
        self.metadataOverheadBytes = metadataOverheadBytes
        self.estimatedImageBytes = estimatedImageBytes
        self.fileCount = fileCount
        self.folderCount = folderCount
        self.sectorSummary = sectorSummary
        self.exceedsCapacity = exceedsCapacity
        self.onChangeCapacityClick = onChangeCapacityClick
    }
}

private struct UsageMetricColumn: View {
    @Environment(\.palette) private var palette
    let title: String
    let value: String
    var valueColor: Color? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(DiscForgeFont.labelSmall())
                .foregroundStyle(palette.onSurfaceVariant)
            Text(value)
                .font(DiscForgeFont.bodySmall())
                .fontWeight(.semibold)
                .foregroundStyle(valueColor ?? palette.onSurface)
        }
    }
}
