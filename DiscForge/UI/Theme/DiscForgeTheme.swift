import SwiftUI

// MARK: - Theme mode

enum ThemeMode: String, CaseIterable, Identifiable, Codable {
    case system = "SYSTEM"
    case dark = "DARK"
    case light = "LIGHT"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "System"
        case .dark: return "Dark"
        case .light: return "Light"
        }
    }

    /// `nil` follows the system appearance.
    var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .dark: return .dark
        case .light: return .light
        }
    }
}

// MARK: - Palette

extension Color {
    /// 0xRRGGBB initializer.
    init(hex: UInt32) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: 1.0)
    }
}

/// Material-style colour roles (Optical Midnight dark / Precision Alabaster light).
struct DiscForgePalette {
    let primary: Color
    let onPrimary: Color
    let primaryContainer: Color
    let onPrimaryContainer: Color
    let secondary: Color
    let onSecondary: Color
    let secondaryContainer: Color
    let onSecondaryContainer: Color
    let tertiary: Color
    let onTertiary: Color
    let tertiaryContainer: Color
    let onTertiaryContainer: Color
    let background: Color
    let onBackground: Color
    let surface: Color
    let onSurface: Color
    let surfaceVariant: Color
    let onSurfaceVariant: Color
    let surfaceContainerLow: Color
    let surfaceContainer: Color
    let surfaceContainerHigh: Color
    let outline: Color

    // Semantic status tokens
    let success = Color(hex: 0x10B981)
    let warning = Color(hex: 0xF59E0B)
    let error = Color(hex: 0xEF4444)

    static let dark = DiscForgePalette(
        primary: Color(hex: 0x4CD9FF),
        onPrimary: Color(hex: 0x003544),
        primaryContainer: Color(hex: 0x004E63),
        onPrimaryContainer: Color(hex: 0xB5ECFF),
        secondary: Color(hex: 0x8FB4FF),
        onSecondary: Color(hex: 0x002D6C),
        secondaryContainer: Color(hex: 0x1A3E78),
        onSecondaryContainer: Color(hex: 0xD6E2FF),
        tertiary: Color(hex: 0xFFB951),
        onTertiary: Color(hex: 0x452B00),
        tertiaryContainer: Color(hex: 0x633F00),
        onTertiaryContainer: Color(hex: 0xFFDDB3),
        background: Color(hex: 0x0A0F1A),
        onBackground: Color(hex: 0xE2E8F5),
        surface: Color(hex: 0x0E1523),
        onSurface: Color(hex: 0xE2E8F5),
        surfaceVariant: Color(hex: 0x192235),
        onSurfaceVariant: Color(hex: 0x9FB0CC),
        surfaceContainerLow: Color(hex: 0x121A2A),
        surfaceContainer: Color(hex: 0x172134),
        surfaceContainerHigh: Color(hex: 0x1F2B42),
        outline: Color(hex: 0x33425E)
    )

    static let light = DiscForgePalette(
        primary: Color(hex: 0x006480),
        onPrimary: Color(hex: 0xFFFFFF),
        primaryContainer: Color(hex: 0xBBEBFF),
        onPrimaryContainer: Color(hex: 0x001F29),
        secondary: Color(hex: 0x1E56A0),
        onSecondary: Color(hex: 0xFFFFFF),
        secondaryContainer: Color(hex: 0xD8E5FF),
        onSecondaryContainer: Color(hex: 0x001A41),
        tertiary: Color(hex: 0x9E5A00),
        onTertiary: Color(hex: 0xFFFFFF),
        tertiaryContainer: Color(hex: 0xFFDDB7),
        onTertiaryContainer: Color(hex: 0x341A00),
        background: Color(hex: 0xF3F6FB),
        onBackground: Color(hex: 0x111827),
        surface: Color(hex: 0xFAFCFF),
        onSurface: Color(hex: 0x111827),
        surfaceVariant: Color(hex: 0xE4ECF7),
        onSurfaceVariant: Color(hex: 0x475569),
        surfaceContainerLow: Color(hex: 0xEEF3FA),
        surfaceContainer: Color(hex: 0xE7EEF8),
        surfaceContainerHigh: Color(hex: 0xDEE7F4),
        outline: Color(hex: 0xCBD5E1)
    )
}

private struct PaletteKey: EnvironmentKey {
    static let defaultValue = DiscForgePalette.dark
}

extension EnvironmentValues {
    var palette: DiscForgePalette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}

// MARK: - Shapes

enum DiscForgeRadius {
    static let extraSmall: CGFloat = 6
    static let small: CGFloat = 10
    static let medium: CGFloat = 16
    static let large: CGFloat = 22
    static let extraLarge: CGFloat = 28
}

// MARK: - Typography

enum DiscForgeFont {
    private static let spaceGrotesk = "SpaceGroteskLight-Regular"
    private static let plusJakarta = "PlusJakartaSans-Regular"
    private static let jetBrainsMono = "JetBrainsMono-Regular"

    static func displaySmall() -> Font { .custom(spaceGrotesk, fixedSize: 32).weight(.bold) }
    static func headlineMedium() -> Font { .custom(spaceGrotesk, fixedSize: 26).weight(.semibold) }
    static func headlineSmall() -> Font { .custom(spaceGrotesk, fixedSize: 22).weight(.semibold) }
    static func titleLarge() -> Font { .custom(spaceGrotesk, fixedSize: 19).weight(.semibold) }
    static func titleMedium() -> Font { .custom(plusJakarta, fixedSize: 16).weight(.semibold) }
    static func titleSmall() -> Font { .custom(plusJakarta, fixedSize: 14).weight(.semibold) }
    static func bodyLarge() -> Font { .custom(plusJakarta, fixedSize: 15) }
    static func bodyMedium() -> Font { .custom(plusJakarta, fixedSize: 14) }
    static func bodySmall() -> Font { .custom(plusJakarta, fixedSize: 12) }
    static func labelLarge() -> Font { .custom(plusJakarta, fixedSize: 14).weight(.semibold) }
    static func labelMedium() -> Font { .custom(plusJakarta, fixedSize: 12).weight(.medium) }
    static func labelSmall() -> Font { .custom(jetBrainsMono, fixedSize: 11).weight(.medium) }
    static func mono(_ size: CGFloat) -> Font { .custom(jetBrainsMono, fixedSize: size) }
}

// MARK: - Theme application

private struct DiscForgeThemeModifier: ViewModifier {
    let mode: ThemeMode
    @Environment(\.colorScheme) private var systemScheme

    func body(content: Content) -> some View {
        let scheme = mode.preferredColorScheme ?? systemScheme
        let palette = scheme == .dark ? DiscForgePalette.dark : DiscForgePalette.light
        content
            .environment(\.palette, palette)
            .tint(palette.primary)
            .foregroundStyle(palette.onSurface)
            .font(DiscForgeFont.bodyMedium())
            .preferredColorScheme(mode.preferredColorScheme)
    }
}

extension View {
    func discForgeTheme(mode: ThemeMode) -> some View {
        modifier(DiscForgeThemeModifier(mode: mode))
    }
}
