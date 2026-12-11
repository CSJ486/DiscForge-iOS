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
    var inspectedImage: ImageInspectionResult? = nil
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
            DashboardAction(id: "dash_image_properties", title: "Disc Details", subtitle: "Type, capacity & free space", systemImage: "checkmark.seal", action: { onNavigate(.properties) }),
            DashboardAction(id: "dash_settings", title: "Settings", subtitle: "Language, theme & defaults", systemImage: "gearshape", action: { onNavigate(.settings) }),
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

                Text("Project Storage Usage").font(DiscForgeFont.titleMedium())

                DiscUsageIndicator(
                    stats: projectState.capacityStats,
                    capacityConfig: projectState.capacityConfig,
                    onChangeCapacityClick: { onNavigate(.capacity) }
                )

                Text("Disc Details").font(DiscForgeFont.titleMedium())

                DiscDetailsDashboardCard(
                    inspected: inspectedImage,
                    onOpenDiscClick: onOpenExistingIso,
                    onOpenExplorerClick: { onNavigate(.explorer) },
                    onOpenFullDetailsClick: { onNavigate(.properties) }
                )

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
            }
            .padding(16)
        }
        .background(palette.background)
    }

    private var displayProjectName: String {
        if projectState.projectName.isBlank || projectState.projectName == "Untitled Optical Disc" {
            return "Untitled Optical Disc"
        }
        return projectState.projectName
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
                        .foregroundStyle(Color.white)
                    Text("\(displayProjectName) • \(projectState.fsConfig.summaryLabel())")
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
}
