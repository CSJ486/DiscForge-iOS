import SwiftUI

/// Static app identity used by the About and legal screens.
enum AppInfo {
    static let bundleId = "com.csj486.discforge"
    static let versionName = "1.0.0"
}

private struct LegalHeader: View {
    @Environment(\.palette) private var palette
    let systemImage: String
    let title: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage).foregroundStyle(palette.primary)
            Text(title).font(DiscForgeFont.headlineSmall())
        }
    }
}

private struct LegalHeading: View {
    let text: String
    var body: some View {
        Text(text)
            .font(DiscForgeFont.titleSmall())
            .fontWeight(.bold)
    }
}

struct LicenseScreen: View {
    @Environment(\.palette) private var palette

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                LegalHeader(systemImage: "hammer", title: "DiscForge App License")
                Text("End-User Application License Agreement for DiscForge (\(AppInfo.bundleId))")
                    .font(DiscForgeFont.labelMedium())
                    .foregroundStyle(palette.primary)

                DFCard(spacing: 10) {
                    LegalHeading(text: "1. Grant of License")
                    Text("Copyright (c) 2026 RiziqMaulana (CSJ486 / CSJArchive). You are granted a personal, non-exclusive, royalty-free right to install and use the DiscForge iOS application to author, inspect, convert, extract, and manage optical disc images (.iso, .bin/.cue, .mdf/.mds), floppy disk images (.img/.ima), and virtual disk files (.vhd) locally on your device.")
                        .font(DiscForgeFont.bodySmall())
                    LegalHeading(text: "2. Offline User Responsibility")
                    Text("All disc images, bootable floppy images, audio tracks, and archives authored or extracted using DiscForge remain entirely under your control on device storage. You are solely responsible for ensuring you possess the rights to any media, operating system installers, or bootloaders you package into disc images.")
                        .font(DiscForgeFont.bodySmall())
                    LegalHeading(text: "3. Warranty Disclaimer")
                    Text("THE DISCFORGE APPLICATION IS PROVIDED \"AS IS\", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE, AND NON-INFRINGEMENT. ALWAYS VERIFY CRITICAL BOOTABLE OR ARCHIVAL IMAGES BEFORE DEPLOYMENT.")
                        .font(DiscForgeFont.bodySmall())
                }
            }
            .padding(16)
        }
        .background(palette.background)
    }
}

struct OpenSourceLicensesScreen: View {
    @Environment(\.palette) private var palette
    @Environment(\.openURL) private var openURL

    private let components: [(name: String, license: String, desc: String)] = [
        (
            "DiscUtils Concepts & Optical/Disk Format Utilities",
            "MIT License • https://github.com/DiscUtils/DiscUtils",
            "DiscForge's DiscUtils Toolkit integrates design concepts for MBR, FAT12/FAT16/FAT32 BPB, ISO 9660, Joliet, El Torito, UDF, and Microsoft Fixed VHD footer inspection and sector math."
        ),
        (
            "Apple SwiftUI, Foundation, CryptoKit, AVFoundation & UserNotifications",
            "Apple platform frameworks (SDK license)",
            "Used for the declarative UI, security-scoped file access, checksum hashing, audio decoding and local progress/completion notifications."
        ),
        (
            "Swift Standard Library & Swift Concurrency",
            "Apache License 2.0 with Runtime Library Exception",
            "Used for asynchronous streaming sector writers, audio/video image conversion pipelines, and structured concurrency."
        ),
        (
            "ECMA-119, OSTA UDF, El Torito, Red Book, RFC 9639 & ISO 11172-3",
            "Open Industry Format Specifications",
            "Used natively in pure Swift by DiscForge for offline ISO/UDF mastering, El Torito bootable discs, FLAC lossless audio ripping, and MPEG-1 Layer III 320 kbps CBR audio ripping."
        )
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                LegalHeader(systemImage: "chevron.left.forwardslash.chevron.right", title: "Open Source Licenses")
                DFCaption(text: "Third-party libraries, specifications, and open-source notices included inside the DiscForge iOS application.")

                Button {
                    if let url = URL(string: "https://github.com/DiscUtils/DiscUtils") { openURL(url) }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("DiscUtils Project on GitHub").font(DiscForgeFont.titleSmall()).fontWeight(.bold)
                            Text("github.com/DiscUtils/DiscUtils").font(DiscForgeFont.bodySmall())
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "arrow.up.right.square")
                    }
                    .padding(14)
                    .background(palette.primaryContainer.opacity(0.45), in: RoundedRectangle(cornerRadius: DiscForgeRadius.medium, style: .continuous))
                }
                .buttonStyle(.plain)

                ForEach(Array(components.enumerated()), id: \.offset) { _, item in
                    DFCard(spacing: 4, padding: 14) {
                        Text(item.name).font(DiscForgeFont.titleSmall())
                        Text(item.license).font(DiscForgeFont.labelSmall()).foregroundStyle(palette.primary)
                        DFCaption(text: item.desc)
                    }
                }
            }
            .padding(16)
        }
        .background(palette.background)
    }
}

struct PrivacyPolicyScreen: View {
    @Environment(\.palette) private var palette

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                LegalHeader(systemImage: "hand.raised", title: "App Privacy Policy")
                Text("Effective for the DiscForge iOS application (\(AppInfo.bundleId))")
                    .font(DiscForgeFont.labelMedium())
                    .foregroundStyle(palette.primary)

                DFCard(spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.shield").foregroundStyle(palette.primary)
                        LegalHeading(text: "100% Offline & Zero Tracking")
                    }
                    Text("DiscForge does NOT collect, transmit, sell, or share any personal data, analytics, crash telemetry, advertising identifiers, or user file contents to any external server.")
                        .font(DiscForgeFont.bodySmall())
                    LegalHeading(text: "File Access (Security-Scoped URLs)")
                    Text("DiscForge accesses only the specific files, folders, and output destinations you explicitly pick via the iOS system file picker. Access is granted by iOS for the picked items only and is used so authored projects can read source files without unnecessary copies.")
                        .font(DiscForgeFont.bodySmall())
                    LegalHeading(text: "Local Preferences & Cache")
                    Text("App settings (theme mode, default authoring profile, recent project list) are stored solely in the app's private preferences. Temporary files used during compressed boot image (.imz) unpacking or audio transcoding live in app cache storage and are cleaned up automatically.")
                        .font(DiscForgeFont.bodySmall())
                    LegalHeading(text: "Notifications")
                    Text("If you allow notifications, DiscForge posts local notifications about long-running tasks. No push services are used and no data leaves your device.")
                        .font(DiscForgeFont.bodySmall())
                    LegalHeading(text: "External Links")
                    Text("Optional creator social links and open-source repository links in About/Licenses open your browser only when you tap them.")
                        .font(DiscForgeFont.bodySmall())
                }
            }
            .padding(16)
        }
        .background(palette.background)
    }
}
