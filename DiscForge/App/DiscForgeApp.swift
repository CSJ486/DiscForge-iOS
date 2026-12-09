import SwiftUI
import UniformTypeIdentifiers

@main
struct DiscForgeApp: App {
    @State private var viewModel = DiscForgeViewModel()

    private var appLocale: Locale {
        if let id = AppLanguage.fromCode(viewModel.settings.languageCode).localeIdentifier {
            return Locale(identifier: id)
        }
        return Locale.current
    }

    private var appLayoutDirection: LayoutDirection {
        let language = AppLanguage.resolveEffective(viewModel.settings.languageCode)
        return language.isRtl ? .rightToLeft : .leftToRight
    }

    var body: some Scene {
        WindowGroup {
            DiscForgeRootView(viewModel: viewModel)
                .discForgeTheme(mode: viewModel.settings.themeMode)
                .environment(\.locale, appLocale)
                .environment(\.layoutDirection, appLayoutDirection)
        }
    }
}

// MARK: - Root

private struct PrimaryTab: Identifiable {
    let destination: AppDestination
    let systemImage: String
    let shortLabel: String
    var id: String { destination.id }
}

private let primaryTabs: [PrimaryTab] = [
    PrimaryTab(destination: .dashboard, systemImage: "square.grid.2x2", shortLabel: "Home"),
    PrimaryTab(destination: .author, systemImage: "folder.badge.plus", shortLabel: "Author"),
    PrimaryTab(destination: .explorer, systemImage: "folder", shortLabel: "Explorer"),
    PrimaryTab(destination: .templates, systemImage: "rectangle.stack", shortLabel: "Templates"),
    PrimaryTab(destination: .settings, systemImage: "gearshape", shortLabel: "Settings")
]

struct DiscForgeRootView: View {
    @Environment(\.palette) private var palette
    @Environment(\.horizontalSizeClass) private var sizeClass
    let viewModel: DiscForgeViewModel

    @State private var selectedTab: AppDestination = .dashboard
    @State private var path: [AppDestination] = []
    @State private var showOpenIso = false
    @State private var showBuildDestination = false

    private var isWide: Bool { sizeClass == .regular }
    private var isPrimary: (AppDestination) -> Bool {
        { dest in primaryTabs.contains(where: { $0.destination == dest }) }
    }

    var body: some View {
        HStack(spacing: 0) {
            if isWide { rail }
            NavigationStack(path: $path) {
                content(for: selectedTab)
                    .navigationTitle(selectedTab.label)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { buildChip }
                    .navigationDestination(for: AppDestination.self) { dest in
                        content(for: dest)
                            .navigationTitle(dest.label)
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar { buildChip }
                    }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !isWide && path.isEmpty { bottomBar }
        }
        .background(palette.background)
        .overlay(alignment: .bottom) { banner }
        .overlay { processingOverlay }
        .task {
            _ = await DiscNotificationHelper.requestAuthorizationIfNeeded()
        }
        .onOpenURL { url in
            viewModel.openAndInspectIso(url)
            path = []
            selectedTab = .explorer
        }
        .fileImporter(isPresented: $showOpenIso, allowedContentTypes: [.item], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                viewModel.openAndInspectIso(url)
                navigate(.explorer)
            }
        }
        .exportDestinationDialog(isPresented: $showBuildDestination) { folder in
            let state = viewModel.projectState
            let base = state.suggestedOutputBaseName()
            let ext = state.fsConfig.outputFormat.fileExtension
            viewModel.startImageCreation(
                folder: folder,
                binDisplayName: "\(base).\(ext)",
                writeCueSidecar: state.fsConfig.outputFormat == .binCue
            )
        }
        .sheet(isPresented: Binding(
            get: { viewModel.buildProgress != nil && !viewModel.isBuildDialogMinimized },
            set: { shown in
                if !shown { dismissBuildSheetByGesture() }
            }
        )) {
            if let progress = viewModel.buildProgress {
                ImageBuildProgressSheet(
                    progress: progress,
                    onCancel: { viewModel.cancelImageBuild() },
                    onDismiss: { viewModel.dismissBuildProgress() },
                    onMinimize: { viewModel.minimizeBuildDialog() }
                )
                .interactiveDismissDisabled(false)
            }
        }
        .sheet(isPresented: Binding(
            get: { viewModel.fileConflictPrompt != nil },
            set: { shown in
                if !shown && viewModel.fileConflictPrompt != nil {
                    viewModel.resolveFileConflict(action: .cancel, applyToAll: false)
                }
            }
        )) {
            if let prompt = viewModel.fileConflictPrompt {
                FileConflictSheet(prompt: prompt) { action, applyToAll in
                    viewModel.resolveFileConflict(action: action, applyToAll: applyToAll)
                }
                .interactiveDismissDisabled(true)
            }
        }
    }

    // MARK: Navigation helpers

    private func navigate(_ dest: AppDestination) {
        if isPrimary(dest) {
            path = []
            selectedTab = dest
        } else {
            path.append(dest)
        }
    }

    private func dismissBuildSheetByGesture() {
        guard let progress = viewModel.buildProgress else { return }
        let finished = progress.isCompleted || progress.isCancelled || progress.errorMessage != nil
        if finished {
            viewModel.dismissBuildProgress()
        } else {
            viewModel.minimizeBuildDialog()
        }
    }

    // MARK: Chrome

    @ToolbarContentBuilder
    private var buildChip: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            if let build = viewModel.buildProgress,
               viewModel.isBuildDialogMinimized,
               !build.isCompleted, !build.isCancelled, build.errorMessage == nil {
                Button {
                    viewModel.reopenBuildDialog()
                } label: {
                    Text("Building \(Int(build.percentage * 100))%")
                        .font(DiscForgeFont.labelMedium())
                }
            }
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 0) {
            ForEach(primaryTabs) { tab in
                let selected = selectedTab == tab.destination
                Button {
                    navigate(tab.destination)
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tab.systemImage).font(.system(size: 20))
                        Text(tab.shortLabel).font(DiscForgeFont.labelSmall())
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .foregroundStyle(selected ? palette.primary : palette.onSurfaceVariant)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.shortLabel)
            }
        }
        .background(palette.surfaceContainer.ignoresSafeArea(edges: .bottom))
    }

    private var rail: some View {
        VStack(spacing: 12) {
            ForEach(primaryTabs) { tab in
                let selected = selectedTab == tab.destination
                Button {
                    navigate(tab.destination)
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tab.systemImage).font(.system(size: 20))
                        Text(tab.shortLabel).font(DiscForgeFont.labelSmall())
                    }
                    .frame(width: 72, height: 56)
                    .foregroundStyle(selected ? palette.onPrimaryContainer : palette.onSurfaceVariant)
                    .background(selected ? palette.primaryContainer : Color.clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(.top, 12)
        .frame(width: 88)
        .background(palette.surfaceContainerLow)
    }

    @ViewBuilder
    private var banner: some View {
        if let message = viewModel.projectState.statusBanner {
            Text(message)
                .font(DiscForgeFont.bodySmall())
                .foregroundStyle(palette.background)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(palette.onSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.bottom, isWide ? 16 : 70)
                .padding(.horizontal, 16)
                .transition(.opacity)
                .task(id: message) {
                    try? await Task.sleep(nanoseconds: 3_500_000_000)
                    if !Task.isCancelled { viewModel.clearStatusBanner() }
                }
        }
    }

    @ViewBuilder
    private var processingOverlay: some View {
        if let message = viewModel.processingMessage, viewModel.fileConflictPrompt == nil {
            DFProcessingOverlay(message: message)
        }
    }

    // MARK: Screens

    @ViewBuilder
    private func content(for dest: AppDestination) -> some View {
        switch dest {
        case .dashboard:
            DashboardScreen(
                projectState: viewModel.projectState,
                inspectedImage: viewModel.inspectedImage,
                onNewDiscImage: {
                    viewModel.createNewBlankProject()
                    navigate(.author)
                },
                onOpenExistingIso: { showOpenIso = true },
                onExtractIso: {
                    if viewModel.inspectedImage == nil {
                        showOpenIso = true
                    } else {
                        navigate(.explorer)
                    }
                },
                onNavigate: { navigate($0) }
            )
        case .author:
            AuthoringScreen(
                viewModel: viewModel,
                onNavigate: { navigate($0) },
                onCreateImage: { showBuildDestination = true }
            )
        case .explorer:
            IsoExplorerScreen(
                viewModel: viewModel,
                onEditInWorkspace: {
                    viewModel.importOpenedIsoToWorkspace {
                        navigate(.author)
                    }
                },
                onInspectProperties: { navigate(.properties) }
            )
        case .templates:
            TemplatesScreen(
                activeTemplateId: viewModel.projectState.activeTemplate?.id,
                preserveLegacyVcdFiles: viewModel.projectState.preserveLegacyVcdFiles,
                onToggleLegacyVcd: { viewModel.togglePreserveLegacyVcdFiles($0) },
                onSelectTemplate: { template in
                    viewModel.applyTemplate(template)
                    navigate(.author)
                }
            )
        case .capacity:
            CapacityConfigScreen(
                capacityConfig: viewModel.projectState.capacityConfig,
                capacityStats: viewModel.projectState.capacityStats,
                volumeLabel: viewModel.projectState.metadata.volumeLabel,
                onVolumeLabelChange: { label in
                    viewModel.updateMetadata { var m = $0; m.volumeLabel = label; return m }
                },
                onUpdateCapacity: { transform in viewModel.updateCapacityConfig(transform) },
                onApplyCapacity: { config, label in
                    viewModel.applyCapacityWithFeedback(newConfig: config, volumeLabel: label)
                    if !path.isEmpty { path.removeLast() }
                }
            )
        case .properties:
            ImagePropertiesScreen(viewModel: viewModel, onOpenImage: { showOpenIso = true })
        case .floppyCreator:
            FloppyCreatorScreen(viewModel: viewModel, onAttachedToBoot: {
                path = []
                selectedTab = .author
            })
        case .converter:
            DiscConverterScreen(viewModel: viewModel, onOpenExplorer: { navigate(.explorer) })
        case .discutils:
            DiscUtilsScreen(viewModel: viewModel)
        case .settings:
            SettingsScreen(
                settings: viewModel.settings,
                onUpdateSettings: { transform in viewModel.updateSettings(transform) },
                onOpenAbout: { navigate(.about) },
                onOpenLicense: { navigate(.license) },
                onOpenOpenSourceLicenses: { navigate(.openSourceLicenses) },
                onOpenPrivacyPolicy: { navigate(.privacyPolicy) }
            )
        case .about:
            AboutScreen(
                onOpenLicense: { navigate(.license) },
                onOpenOpenSourceLicenses: { navigate(.openSourceLicenses) },
                onOpenPrivacyPolicy: { navigate(.privacyPolicy) }
            )
        case .license:
            LicenseScreen()
        case .openSourceLicenses:
            OpenSourceLicensesScreen()
        case .privacyPolicy:
            PrivacyPolicyScreen()
        }
    }
}
