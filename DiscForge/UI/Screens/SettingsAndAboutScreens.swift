import SwiftUI

struct SettingsScreen: View {
    @Environment(\.palette) private var palette

    let settings: AppSettings
    let onUpdateSettings: (@escaping (AppSettings) -> AppSettings) -> Void
    var onOpenAbout: () -> Void = {}
    var onOpenLicense: () -> Void = {}
    var onOpenOpenSourceLicenses: () -> Void = {}
    var onOpenPrivacyPolicy: () -> Void = {}

    @State private var showLanguageSheet = false

    private var selectedLanguage: AppLanguage { AppLanguage.fromCode(settings.languageCode) }
    private var resolvedLanguage: AppLanguage { AppLanguage.resolveEffective(settings.languageCode) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Settings").font(DiscForgeFont.headlineSmall())

                Text("App Language").font(DiscForgeFont.titleMedium())
                DFCaption(text: "Choose the display language. DiscForge follows the system language by default.")
                Button {
                    showLanguageSheet = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "globe").foregroundStyle(palette.primary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(selectedLanguage == .system
                                 ? "System Default (\(resolvedLanguage.nativeName))"
                                 : selectedLanguage.nativeName)
                                .font(DiscForgeFont.titleSmall())
                                .lineLimit(1)
                            DFCaption(text: selectedLanguage == .system
                                      ? "\(resolvedLanguage.englishName) • 26+ languages"
                                      : selectedLanguage.englishName)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.up.chevron.down").foregroundStyle(palette.onSurfaceVariant)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                    .background(palette.surfaceContainerLow, in: RoundedRectangle(cornerRadius: DiscForgeRadius.medium, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings_language_button")

                Divider()

                Text("Appearance").font(DiscForgeFont.titleMedium())
                HStack(spacing: 8) {
                    ForEach(ThemeMode.allCases) { mode in
                        DFChip(title: mode.label, selected: settings.themeMode == mode) {
                            onUpdateSettings { var s = $0; s.themeMode = mode; return s }
                        }
                    }
                }

                Divider()
                Text("Authoring Defaults").font(DiscForgeFont.titleMedium())
                ForEach(FileSystemPreset.allCases) { preset in
                    Button {
                        onUpdateSettings { var s = $0; s.defaultFileSystemPreset = preset; return s }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: settings.defaultFileSystemPreset == preset ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(palette.primary)
                            Text(preset.displayName).font(DiscForgeFont.bodyMedium())
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Divider()
                toggleRow(
                    title: "Preserve Legacy VCD Autorun Files",
                    detail: "Include AUTORUN.INF, VCD_PLAY.EXE, and desktop.ini when instantiating VCD 2.0.",
                    isOn: settings.preserveLegacyVcdFiles
                ) { checked in onUpdateSettings { var s = $0; s.preserveLegacyVcdFiles = checked; return s } }

                toggleRow(
                    title: "Verify ISO Integrity After Creation",
                    detail: "Automatically inspect volume descriptors and directory records after writing each ISO image.",
                    isOn: settings.verifyAfterWrite
                ) { checked in onUpdateSettings { var s = $0; s.verifyAfterWrite = checked; return s } }

                toggleRow(
                    title: "Show Progress Notifications",
                    detail: "Post a local notification with the progress of long-running builds, extractions and conversions.",
                    isOn: settings.showBackgroundProgressNotification
                ) { checked in onUpdateSettings { var s = $0; s.showBackgroundProgressNotification = checked; return s } }

                toggleRow(
                    title: "Play Sound on Completion",
                    detail: "Use the default notification sound when a task finishes.",
                    isOn: settings.notifyWithDefaultSound
                ) { checked in onUpdateSettings { var s = $0; s.notifyWithDefaultSound = checked; return s } }

                toggleRow(
                    title: "Keep Running in Background",
                    detail: "Ask iOS for extra background time so a running task can finish after you leave the app. iOS limits this to roughly half a minute.",
                    isOn: settings.keepAliveForegroundService
                ) { checked in onUpdateSettings { var s = $0; s.keepAliveForegroundService = checked; return s } }

                Divider()
                DFPrimaryButton(title: "About DiscForge, Creator & Links", systemImage: "info.circle", action: onOpenAbout)

                Divider()
                Text("Legal & Privacy (DiscForge App)").font(DiscForgeFont.titleMedium())
                DFSecondaryButton(title: "App License", systemImage: "hammer", action: onOpenLicense)
                DFSecondaryButton(title: "Open Source Licenses (incl. DiscUtils)", systemImage: "chevron.left.forwardslash.chevron.right", action: onOpenOpenSourceLicenses)
                DFSecondaryButton(title: "Privacy Policy", systemImage: "hand.raised", action: onOpenPrivacyPolicy)
            }
            .padding(16)
        }
        .background(palette.background)
        .sheet(isPresented: $showLanguageSheet) {
            LanguagePickerSheet(selected: selectedLanguage, resolved: resolvedLanguage) { lang in
                onUpdateSettings { var s = $0; s.languageCode = lang.code; return s }
                showLanguageSheet = false
            }
        }
    }

    private func toggleRow(title: String, detail: String, isOn: Bool, onChange: @escaping (Bool) -> Void) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(DiscForgeFont.titleSmall())
                DFCaption(text: detail)
            }
            Toggle("", isOn: Binding(get: { isOn }, set: onChange))
                .labelsHidden()
                .accessibilityLabel(title)
        }
    }
}

private struct LanguagePickerSheet: View {
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    let selected: AppLanguage
    let resolved: AppLanguage
    let onPick: (AppLanguage) -> Void

    @State private var query = ""

    private var filtered: [AppLanguage] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return AppLanguage.allCases }
        return AppLanguage.allCases.filter {
            $0.englishName.localizedCaseInsensitiveContains(q)
                || $0.nativeName.localizedCaseInsensitiveContains(q)
                || $0.code.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        DFNavigationContainer {
            List(filtered) { lang in
                Button {
                    onPick(lang)
                } label: {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(lang == .system ? "System Default" : lang.nativeName)
                                    .font(DiscForgeFont.titleSmall())
                                    .fontWeight(selected == lang ? .bold : .medium)
                                    .foregroundStyle(selected == lang ? palette.primary : palette.onSurface)
                                if lang.isRtl {
                                    Text("RTL")
                                        .font(DiscForgeFont.labelSmall())
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(palette.secondaryContainer, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                }
                            }
                            DFCaption(text: lang == .system ? resolved.nativeName : lang.englishName)
                        }
                        Spacer(minLength: 0)
                        if selected == lang {
                            Image(systemName: "checkmark").foregroundStyle(palette.primary)
                        }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("lang_option_\(lang.code)")
            }
            .searchable(text: $query, prompt: "Search languages")
            .navigationTitle("Select Language")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }
}

private struct SocialLinkItem: Identifiable {
    var id: String { platform }
    let platform: String
    let subtitle: String
    let url: String
    let systemImage: String
}

struct AboutScreen: View {
    @Environment(\.palette) private var palette
    @Environment(\.openURL) private var openURL

    var onOpenLicense: () -> Void = {}
    var onOpenOpenSourceLicenses: () -> Void = {}
    var onOpenPrivacyPolicy: () -> Void = {}

    private let socialLinks: [SocialLinkItem] = [
        SocialLinkItem(platform: "YouTube", subtitle: "m.youtube.com/@csjarchive", url: "https://m.youtube.com/@csjarchive", systemImage: "play.circle"),
        SocialLinkItem(platform: "Discord Server", subtitle: "discord.gg/mB2n8tQGCq", url: "https://discord.gg/mB2n8tQGCq", systemImage: "bubble.left.and.bubble.right"),
        SocialLinkItem(platform: "DeviantArt", subtitle: "deviantart.com/riziqmaulana", url: "https://deviantart.com/riziqmaulana", systemImage: "paintpalette"),
        SocialLinkItem(platform: "Internet Archive", subtitle: "archive.org/details/@riziq_maulana", url: "https://archive.org/details/@riziq_maulana", systemImage: "archivebox"),
        SocialLinkItem(platform: "GitHub", subtitle: "github.com/CSJ486/", url: "https://github.com/CSJ486/", systemImage: "chevron.left.forwardslash.chevron.right")
    ]

    private let matrix: [(format: String, status: String, full: Bool)] = [
        ("ISO 9660 (Levels 1, 2, 3 >4GB)", "Implemented", true),
        ("Joliet Unicode Extension (UCS-2BE)", "Implemented", true),
        ("Rock Ridge POSIX (SUSP/NM/PX/TF)", "Implemented", true),
        ("El Torito Bootable Catalog & Image", "Implemented", true),
        ("UDF 1.02 / 1.50 / 2.00 / 2.01 / 2.50 / 2.60", "Implemented", true),
        ("Hybrid & Bridge (ISO+Joliet+UDF)", "Implemented", true),
        ("BIN / CUE Raw 2352-byte Output", "Implemented", true),
        ("VCD 2.0 Archive + INFO/ENTRIES Authoring", "Folder Layout + Control Data", false),
        ("DVD-Video (VIDEO_TS / AUDIO_TS Bridge)", "Folder Template (Import IFO/VOB)", false),
        ("Direct Hardware Optical Burner Drive", "Not Supported on iOS", false)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("About DiscForge").font(DiscForgeFont.headlineSmall())
                Text("DiscForge is a native offline iOS optical disc authoring engine built with Swift, SwiftUI, security-scoped file access, and deterministic streaming sector pipelines.")
                    .font(DiscForgeFont.bodyMedium())

                DFCard(fill: \.surfaceContainerLow, spacing: 4, padding: 14) {
                    Text("Bundle ID: \(AppInfo.bundleId)").font(DiscForgeFont.labelMedium())
                    DFCaption(text: "Version: \(AppInfo.versionName)", mono: true)
                }

                Text("Creator").font(DiscForgeFont.titleMedium())
                HStack(spacing: 12) {
                    Image(systemName: "person.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(palette.onPrimary)
                        .frame(width: 46, height: 46)
                        .background(palette.primary, in: RoundedRectangle(cornerRadius: DiscForgeRadius.medium, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("RiziqMaulana").font(DiscForgeFont.titleMedium())
                        DFCaption(text: "AKA CSJArchive, CSJA, and CSJ486")
                    }
                    Spacer(minLength: 0)
                }
                .padding(14)
                .background(palette.primaryContainer.opacity(0.45), in: RoundedRectangle(cornerRadius: DiscForgeRadius.medium, style: .continuous))

                Text("Follow Me on Social Media").font(DiscForgeFont.titleMedium())
                VStack(spacing: 0) {
                    ForEach(Array(socialLinks.enumerated()), id: \.element.id) { index, item in
                        Button {
                            if let url = URL(string: item.url) { openURL(url) }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: item.systemImage)
                                    .foregroundStyle(palette.primary)
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.platform).font(DiscForgeFont.titleSmall()).lineLimit(1)
                                    Text(item.subtitle)
                                        .font(DiscForgeFont.bodySmall())
                                        .foregroundStyle(palette.onSurfaceVariant)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "arrow.up.right.square")
                                    .foregroundStyle(palette.onSurfaceVariant)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if index < socialLinks.count - 1 {
                            Divider().padding(.horizontal, 14)
                        }
                    }
                }
                .background(palette.surfaceContainer, in: RoundedRectangle(cornerRadius: DiscForgeRadius.medium, style: .continuous))

                Text("Format Compatibility Matrix").font(DiscForgeFont.titleMedium())
                DFCard(spacing: 10, padding: 14) {
                    ForEach(Array(matrix.enumerated()), id: \.offset) { _, row in
                        HStack(alignment: .center) {
                            Text(row.format)
                                .font(DiscForgeFont.bodySmall())
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(row.status)
                                .font(DiscForgeFont.labelSmall())
                                .foregroundStyle(row.full ? palette.success : palette.warning)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }

                Text("App Legal & Privacy").font(DiscForgeFont.titleMedium())
                HStack(spacing: 8) {
                    DFSecondaryButton(title: "License", action: onOpenLicense)
                    DFSecondaryButton(title: "OSS Notices", action: onOpenOpenSourceLicenses)
                    DFSecondaryButton(title: "Privacy", action: onOpenPrivacyPolicy)
                }
            }
            .padding(16)
        }
        .background(palette.background)
    }
}
