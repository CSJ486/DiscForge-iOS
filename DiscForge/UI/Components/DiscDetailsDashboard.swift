import SwiftUI

/// Summary card for a loaded optical image: type, capacity gauge, free space and quick actions.
struct DiscDetailsDashboardCard: View {
    @Environment(\.palette) private var palette

    let inspected: ImageInspectionResult?
    var onOpenDiscClick: (() -> Void)? = nil
    var onOpenExplorerClick: (() -> Void)? = nil
    var onOpenFullDetailsClick: (() -> Void)? = nil

    @State private var mediaOverride: OpticalDiscType? = nil

    var body: some View {
        if let inspected = inspected {
            loadedCard(inspected)
        } else {
            emptyCard
        }
    }

    // MARK: Empty state

    private var emptyCard: some View {
        DFCard {
            HStack(spacing: 10) {
                iconBadge(systemName: "opticaldisc")
                VStack(alignment: .leading, spacing: 2) {
                    Text("Disc details")
                        .font(DiscForgeFont.titleMedium())
                    Text("Load an optical disc image to see its type, capacity and free space.")
                        .font(DiscForgeFont.bodySmall())
                        .foregroundStyle(palette.onSurfaceVariant)
                }
                Spacer(minLength: 0)
            }
            if let open = onOpenDiscClick {
                Button(action: open) {
                    Label("Load optical disc", systemImage: "folder")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private func iconBadge(systemName: String) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 22))
            .foregroundStyle(palette.onPrimaryContainer)
            .padding(10)
            .background(palette.primaryContainer, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: Loaded state

    private func loadedCard(_ inspected: ImageInspectionResult) -> some View {
        let details = CapacityCalculator.calculateLoadedDiscDetails(inspected: inspected, targetDiscOverride: mediaOverride)
        let integrityColor = inspected.integrity.isValid ? palette.success : palette.warning
        let mediaOptions: [OpticalDiscType] = [.cdR, .dvd, .dvdDl, .bluray]

        return DFCard {
            HStack(spacing: 10) {
                iconBadge(systemName: inspected.isAudioCd ? "music.note.list" : "opticaldisc")
                VStack(alignment: .leading, spacing: 2) {
                    Text(inspected.volumeLabel.isBlank ? inspected.filename : inspected.volumeLabel)
                        .font(DiscForgeFont.titleMedium())
                        .fontWeight(.bold)
                        .lineLimit(1)
                    Text("\(inspected.filename) • \(details.filesystemSummary)")
                        .font(DiscForgeFont.labelSmall())
                        .foregroundStyle(palette.onSurfaceVariant)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                HStack(spacing: 4) {
                    Image(systemName: inspected.integrity.isValid ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 13))
                    Text(details.discType.shortCode)
                        .font(DiscForgeFont.labelSmall())
                        .fontWeight(.bold)
                }
                .foregroundStyle(integrityColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(integrityColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    DFChip(title: "Auto-detect", selected: mediaOverride == nil) { mediaOverride = nil }
                    ForEach(mediaOptions) { option in
                        DFChip(title: option.shortCode, selected: mediaOverride == option) { mediaOverride = option }
                    }
                }
            }

            DiscUsageIndicator(
                usedFileBytes: details.usedSpaceBytes,
                totalCapacityBytes: details.standardCapacityBytes,
                targetCapacityLabel: details.discTypeDisplay,
                targetCategory: details.discType.shortCode,
                fileCount: inspected.fileCount,
                folderCount: inspected.directoryCount,
                sectorSummary: "\(inspected.sectorCount) / \(details.totalSectorsCapacity) sectors (\(inspected.sectorSize) B)",
                exceedsCapacity: details.exceedsStandardCapacity
            )

            HStack(spacing: 10) {
                DiscDetailMetricTile(label: "Disc type", value: details.discTypeDisplay)
                DiscDetailMetricTile(label: "Disc capacity", value: CapacityCalculator.formatBytes(bytes: details.standardCapacityBytes))
            }
            HStack(spacing: 10) {
                DiscDetailMetricTile(
                    label: "Remaining free space",
                    value: details.exceedsStandardCapacity
                        ? "0 B (\(details.discType.shortCode))"
                        : CapacityCalculator.formatBytes(bytes: details.remainingFreeBytes),
                    valueColor: details.exceedsStandardCapacity ? palette.error : palette.success
                )
                DiscDetailMetricTile(label: "Image format", value: details.imageFormat)
            }

            if inspected.isBootable || inspected.hasCopyProtection || details.isFullCapacityDump {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if inspected.isBootable {
                            badgeChip(text: "Bootable (El Torito)", systemName: "arrow.counterclockwise.circle", tint: palette.primary)
                        }
                        if inspected.hasCopyProtection {
                            badgeChip(text: inspected.copyProtectionScheme ?? "Copy Protected", systemName: "lock.shield", tint: palette.warning)
                        }
                        if details.isFullCapacityDump {
                            badgeChip(text: "Padded Full-Sector Image", systemName: nil, tint: palette.primary)
                        }
                    }
                }
            }

            if onOpenExplorerClick != nil || onOpenFullDetailsClick != nil || onOpenDiscClick != nil {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if let explorer = onOpenExplorerClick {
                            Button(action: explorer) {
                                Label("Browse files", systemImage: "folder")
                            }
                            .buttonStyle(.borderedProminent)
                            .frame(minHeight: 44)
                        }
                        if let full = onOpenFullDetailsClick {
                            Button(action: full) {
                                Label("Full disc details", systemImage: "checkmark.seal")
                            }
                            .buttonStyle(.bordered)
                            .frame(minHeight: 44)
                        }
                        if let open = onOpenDiscClick {
                            Button(action: open) {
                                Text("Open another")
                            }
                            .buttonStyle(.bordered)
                            .frame(minHeight: 44)
                        }
                    }
                }
            }
        }
        .onChange(of: inspected.uriString) { _, _ in mediaOverride = nil }
        .onChange(of: inspected.filename) { _, _ in mediaOverride = nil }
    }

    private func badgeChip(text: String, systemName: String?, tint: Color) -> some View {
        Button {
            onOpenFullDetailsClick?()
        } label: {
            HStack(spacing: 5) {
                if let systemName = systemName {
                    Image(systemName: systemName).font(.system(size: 13)).foregroundStyle(tint)
                }
                Text(text).font(DiscForgeFont.labelMedium())
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .overlay(Capsule().stroke(palette.outline.opacity(0.6), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

private struct DiscDetailMetricTile: View {
    @Environment(\.palette) private var palette
    let label: String
    let value: String
    var valueColor: Color? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(DiscForgeFont.labelSmall())
                .foregroundStyle(palette.onSurfaceVariant)
                .lineLimit(1)
            Text(value)
                .font(DiscForgeFont.bodyMedium())
                .fontWeight(.semibold)
                .foregroundStyle(valueColor ?? palette.onSurface)
                .lineLimit(2)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surfaceContainerLow, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
