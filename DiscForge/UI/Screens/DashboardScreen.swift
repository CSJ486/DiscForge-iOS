import SwiftUI

private struct DashboardAction: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let systemImage: String
    let action: () -> Void
}

struct DashboardScreen: View {
    @Environment(\.palette) private var palette
    @Environment(\.horizontalSizeClass) private var sizeClass

    let projectState: DiscProjectUiState
    let recentProjects: [RecentProjectRecord]
    let onNewDiscImage: () -> Void
    let onOpenExistingIso: () -> Void
    let onExtractIso: () -> Void
    let onNavigate: (AppDestination) -> Void

    private var actions: [DashboardAction] {
        [
            DashboardAction(id: "dash_new_disc", title: "New Disc Image", subtitle: "Create blank ISO / UDF", systemImage: "folder.badge.plus", action: onNewDiscImage),
            DashboardAction(id: "dash_open_iso", title: "Open Existing ISO", subtitle: "Load & inspect .iso/.bin", systemImage: "folder", action: onOpenExistingIso),
            DashboardAction(id: "dash_extract_iso", title: "Extract ISO Contents", subtitle: "Unpack files to storage", systemImage: "archivebox", action: onExtractIso),
            DashboardAction(id: "dash_browse_contents", title: "Browse Disc Contents", subtitle: "Manage active disc tree", systemImage: "point.3.connected.trianglepath.dotted", action: { onNavigate(.author) }),
            DashboardAction(id: "dash_templates", title: "Disc Templates", subtitle: "CD, DVD, Audio, Boot", systemImage: "rectangle.stack", action: { onNavigate(.templates) }),
            DashboardAction(id: "dash_floppy_creator", title: "Floppy Creator", subtitle: "Blank / FAT12 .img/.ima", systemImage: "opticaldiscdrive", action: { onNavigate(.floppyCreator) }),
            DashboardAction(id: "dash_converter", title: "CDs Converter", subtitle: "ISO / BIN+CUE / MDF+MDS", systemImage: "arrow.left.arrow.right", action: { onNavigate(.converter) }),
            DashboardAction(id: "dash_discutils", title: "DiscUtils Toolkit", subtitle: "Hex, MBR/ISO/UDF & VHD", systemImage: "wrench.and.screwdriver", action: { onNavigate(.discutils) }),
            DashboardAction(id: "dash_custom_capacity", title: "Custom Capacity", subtitle: "CD/DVD size & sectors", systemImage: "slider.horizontal.3", action: { onNavigate(.capacity) }),
            DashboardAction(id: "dash_image_properties", title: "Image Properties", subtitle: "Metadata & integrity", systemImage: "checkmark.seal", action: { onNavigate(.properties) }),
            DashboardAction(id: "dash_settings", title: "Settings", subtitle: "Theme, defaults & VCD", systemImage: "gearshape", action: { onNavigate(.settings) }),
            DashboardAction(id: "dash_about", title: "About", subtitle: "Creator, links & legal", systemImage: "info.circle", action: { onNavigate(.about) })
        ]
    }

    private var columns: [GridItem] {
        let count = sizeClass == .regular ? 3 : 2
        return Array(repeating: GridItem(.flexible(), spacing: 12), count: count)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                hero

                Text("Authoring & Image Tools").font(DiscForgeFont.titleMedium())

                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(actions) { item in
                        Button(action: item.action) {
                            VStack(alignment: .leading, spacing: 8) {
                                Image(systemName: item.systemImage)
                                    .font(.system(size: 20))
                                    .foregroundStyle(palette.onPrimaryContainer)
                                    .frame(width: 40, height: 40)
                                    .background(palette.primaryContainer, in: RoundedRectangle(cornerRadius: DiscForgeRadius.small, style: .continuous))
                                Text(item.title)
                                    .font(DiscForgeFont.titleSmall())
                                    .lineLimit(1)
                                Text(item.subtitle)
                                    .font(DiscForgeFont.bodySmall())
                                    .foregroundStyle(palette.onSurfaceVariant)
                                    .lineLimit(1)
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading)
                            .background(palette.surfaceContainer, in: RoundedRectangle(cornerRadius: DiscForgeRadius.medium, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier(item.id)
                    }
                }

                HStack {
                    Text("Recent Projects").font(DiscForgeFont.titleMedium())
                    Spacer()
                    DFCaption(text: "\(recentProjects.count) saved", mono: true)
                }

                if recentProjects.isEmpty {
                    HStack(spacing: 14) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 30))
                            .foregroundStyle(palette.onSurfaceVariant)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("No built disc images yet").font(DiscForgeFont.titleSmall())
                            DFCaption(text: "Start a new disc project or pick a CD/DVD/VCD template to author your first .iso or .bin/.cue image.")
                        }
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.surfaceContainerLow, in: RoundedRectangle(cornerRadius: DiscForgeRadius.medium, style: .continuous))
                } else {
                    ForEach(recentProjects) { rec in
                        HStack(spacing: 12) {
                            Image(systemName: "opticaldisc")
                                .font(.system(size: 26))
                                .foregroundStyle(palette.primary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(rec.projectName).font(DiscForgeFont.titleSmall())
                                DFCaption(text: "\(rec.volumeLabel) • \(rec.filesystemSummary)")
                                DFCaption(
                                    text: "\(rec.fileCount) files • \(CapacityCalculator.formatBytes(bytes: rec.usedBytes)) • \(Self.format(rec.updatedAtMillis))",
                                    mono: true
                                )
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.surfaceContainer, in: RoundedRectangle(cornerRadius: DiscForgeRadius.medium, style: .continuous))
                    }
                }
            }
            .padding(16)
        }
        .background(palette.background)
    }

    private var hero: some View {
        ZStack(alignment: .topLeading) {
            Image("DiscHeroBanner")
                .resizable()
                .scaledToFill()
                .frame(maxWidth: .infinity)
                .frame(height: 190)
                .clipped()
            LinearGradient(
                colors: [Color(hex: 0x080D18).opacity(0.93), Color(hex: 0x080D18).opacity(0.67), Color(hex: 0x080D18).opacity(0.2)],
                startPoint: .leading,
                endPoint: .trailing
            )
            VStack(alignment: .leading) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("OFFLINE OPTICAL AUTHORING")
                        .font(DiscForgeFont.labelSmall())
                        .foregroundStyle(Color(hex: 0x7BE3FF))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(palette.primary.opacity(0.2), in: Capsule())
                    Text("DiscForge Studio")
                        .font(DiscForgeFont.headlineMedium())
                        .foregroundStyle(.white)
                    Text("\(projectState.projectName) • \(projectState.fsConfig.summaryLabel())")
                        .font(DiscForgeFont.bodySmall())
                        .foregroundStyle(Color(hex: 0xCBD5E1))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Button {
                    onNavigate(.author)
                } label: {
                    Label("Open Workspace", systemImage: "pencil")
                        .font(DiscForgeFont.labelLarge())
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .foregroundStyle(palette.onPrimary)
                        .background(palette.primary, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(height: 190)
        .clipShape(RoundedRectangle(cornerRadius: DiscForgeRadius.large, style: .continuous))
    }

    private static func format(_ millis: Int) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter.string(from: Date(timeIntervalSince1970: Double(millis) / 1000.0))
    }
}
