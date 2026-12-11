import Foundation

/// In-app display languages (ported 1:1 from the Android `AppLanguage` enum).
enum AppLanguage: String, CaseIterable, Identifiable {
    case system = "system"
    case arabic = "ar"
    case chineseSimplified = "zh-CN"
    case chineseTraditional = "zh-TW"
    case czech = "cs"
    case dutch = "nl"
    case english = "en"
    case filipino = "fil"
    case finnish = "fi"
    case french = "fr"
    case german = "de"
    case greek = "el"
    case hindi = "hi"
    case indonesian = "id"
    case italian = "it"
    case japanese = "ja"
    case korean = "ko"
    case malay = "ms"
    case polish = "pl"
    case portuguese = "pt"
    case russian = "ru"
    case spanish = "es"
    case swedish = "sv"
    case thai = "th"
    case turkish = "tr"
    case ukrainian = "uk"
    case vietnamese = "vi"

    var id: String { rawValue }
    var code: String { rawValue }

    var englishName: String {
        switch self {
        case .system: return "System Default"
        case .arabic: return "Arabic"
        case .chineseSimplified: return "Chinese (Simplified)"
        case .chineseTraditional: return "Chinese (Traditional)"
        case .czech: return "Czech"
        case .dutch: return "Dutch"
        case .english: return "English"
        case .filipino: return "Filipino"
        case .finnish: return "Finnish"
        case .french: return "French"
        case .german: return "German"
        case .greek: return "Greek"
        case .hindi: return "Hindi"
        case .indonesian: return "Indonesian"
        case .italian: return "Italian"
        case .japanese: return "Japanese"
        case .korean: return "Korean"
        case .malay: return "Malay"
        case .polish: return "Polish"
        case .portuguese: return "Portuguese"
        case .russian: return "Russian"
        case .spanish: return "Spanish"
        case .swedish: return "Swedish"
        case .thai: return "Thai"
        case .turkish: return "Turkish"
        case .ukrainian: return "Ukrainian"
        case .vietnamese: return "Vietnamese"
        }
    }

    var nativeName: String {
        switch self {
        case .system: return "System Default"
        case .arabic: return "العربية"
        case .chineseSimplified: return "简体中文"
        case .chineseTraditional: return "繁體中文"
        case .czech: return "Čeština"
        case .dutch: return "Nederlands"
        case .english: return "English"
        case .filipino: return "Filipino"
        case .finnish: return "Suomi"
        case .french: return "Français"
        case .german: return "Deutsch"
        case .greek: return "Ελληνικά"
        case .hindi: return "हिन्दी"
        case .indonesian: return "Bahasa Indonesia"
        case .italian: return "Italiano"
        case .japanese: return "日本語"
        case .korean: return "한국어"
        case .malay: return "Bahasa Melayu"
        case .polish: return "Polski"
        case .portuguese: return "Português"
        case .russian: return "Русский"
        case .spanish: return "Español"
        case .swedish: return "Svenska"
        case .thai: return "ไทย"
        case .turkish: return "Türkçe"
        case .ukrainian: return "Українська"
        case .vietnamese: return "Tiếng Việt"
        }
    }

    var isRtl: Bool { self == .arabic }

    /// Locale identifier used for the SwiftUI environment; `nil` follows the device.
    var localeIdentifier: String? {
        self == .system ? nil : rawValue
    }

    static func fromCode(_ code: String?) -> AppLanguage {
        guard let code = code else { return .system }
        return allCases.first(where: { $0.code.caseInsensitiveCompare(code) == .orderedSame }) ?? .system
    }

    /// Resolves `.system` to the closest supported language for the device locale.
    static func resolveEffective(_ code: String?, deviceLocale: Locale = Locale.current) -> AppLanguage {
        let selected = fromCode(code)
        if selected != .system { return selected }
        return fromDeviceLocale(deviceLocale)
    }

    static func fromDeviceLocale(_ locale: Locale) -> AppLanguage {
        let parts = localeParts(locale)
        let lang = parts.language.lowercased()
        let region = parts.region.uppercased()
        let script = parts.script
        switch lang {
        case "zh":
            if script.caseInsensitiveCompare("Hant") == .orderedSame || ["TW", "HK", "MO"].contains(region) {
                return .chineseTraditional
            }
            return .chineseSimplified
        case "fil", "tl": return .filipino
        case "in": return .indonesian
        default:
            return allCases.first(where: { $0 != .system && $0.code.lowercased() == lang }) ?? .english
        }
    }

    /// Language, region and script codes of a locale. `Locale.Language` needs iOS 16, so iOS 15 reads the older properties.
    private static func localeParts(_ locale: Locale) -> (language: String, region: String, script: String) {
        if #available(iOS 16.0, *) {
            return (
                locale.language.languageCode?.identifier ?? "en",
                locale.region?.identifier ?? "",
                locale.language.script?.identifier ?? ""
            )
        } else {
            return (
                locale.languageCode ?? "en",
                locale.regionCode ?? "",
                locale.scriptCode ?? ""
            )
        }
    }
}
