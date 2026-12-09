import Foundation

struct AppSettings: Equatable, Codable {
    var themeMode: ThemeMode = .system
    var languageCode: String = "system"
    var defaultFileSystemPreset: FileSystemPreset = .iso9660Joliet
    var defaultMediaPreset: DiscMediaPreset = .cdR700
    var preserveLegacyVcdFiles: Bool = true
    var confirmOverwrite: Bool = true
    var verifyAfterWrite: Bool = true
    var notifyWithDefaultSound: Bool = true
    var showBackgroundProgressNotification: Bool = true
    var keepAliveForegroundService: Bool = true
}

/// UserDefaults based replacement for the Android DataStore repository.
final class ProjectStorageRepository {

    private enum Keys {
        static let themeMode = "theme_mode"
        static let appLanguage = "app_language"
        static let defaultFs = "default_fs"
        static let defaultMedia = "default_media"
        static let preserveLegacyVcd = "preserve_legacy_vcd"
        static let confirmOverwrite = "confirm_overwrite"
        static let verifyAfterWrite = "verify_after_write"
        static let notifyDefaultSound = "notify_default_sound"
        static let showBgProgressNotif = "show_bg_progress_notif"
        static let keepAliveFgs = "keep_alive_fgs"
        static let recentProjectsJson = "recent_projects_json"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private func bool(_ key: String, default fallback: Bool) -> Bool {
        if defaults.object(forKey: key) == nil { return fallback }
        return defaults.bool(forKey: key)
    }

    func loadSettings() -> AppSettings {
        var s = AppSettings()
        if let raw = defaults.string(forKey: Keys.themeMode), let v = ThemeMode(rawValue: raw) { s.themeMode = v }
        s.languageCode = defaults.string(forKey: Keys.appLanguage) ?? "system"
        if let raw = defaults.string(forKey: Keys.defaultFs), let v = FileSystemPreset(rawValue: raw) { s.defaultFileSystemPreset = v }
        if let raw = defaults.string(forKey: Keys.defaultMedia), let v = DiscMediaPreset(rawValue: raw) { s.defaultMediaPreset = v }
        s.preserveLegacyVcdFiles = bool(Keys.preserveLegacyVcd, default: true)
        s.confirmOverwrite = bool(Keys.confirmOverwrite, default: true)
        s.verifyAfterWrite = bool(Keys.verifyAfterWrite, default: true)
        s.notifyWithDefaultSound = bool(Keys.notifyDefaultSound, default: true)
        s.showBackgroundProgressNotification = bool(Keys.showBgProgressNotif, default: true)
        s.keepAliveForegroundService = bool(Keys.keepAliveFgs, default: true)
        return s
    }

    func saveSettings(_ s: AppSettings) {
        defaults.set(s.themeMode.rawValue, forKey: Keys.themeMode)
        defaults.set(s.languageCode, forKey: Keys.appLanguage)
        defaults.set(s.defaultFileSystemPreset.rawValue, forKey: Keys.defaultFs)
        defaults.set(s.defaultMediaPreset.rawValue, forKey: Keys.defaultMedia)
        defaults.set(s.preserveLegacyVcdFiles, forKey: Keys.preserveLegacyVcd)
        defaults.set(s.confirmOverwrite, forKey: Keys.confirmOverwrite)
        defaults.set(s.verifyAfterWrite, forKey: Keys.verifyAfterWrite)
        defaults.set(s.notifyWithDefaultSound, forKey: Keys.notifyDefaultSound)
        defaults.set(s.showBackgroundProgressNotification, forKey: Keys.showBgProgressNotif)
        defaults.set(s.keepAliveForegroundService, forKey: Keys.keepAliveFgs)
    }

    func updateSettings(_ transform: (AppSettings) -> AppSettings) -> AppSettings {
        let updated = transform(loadSettings())
        saveSettings(updated)
        return updated
    }

    func loadRecentProjects() -> [RecentProjectRecord] {
        guard let raw = defaults.data(forKey: Keys.recentProjectsJson) else { return [] }
        return (try? JSONDecoder().decode([RecentProjectRecord].self, from: raw)) ?? []
    }

    @discardableResult
    func saveRecentProject(_ record: RecentProjectRecord) -> [RecentProjectRecord] {
        let existing = loadRecentProjects().filter { $0.id != record.id }
        let updated = Array(([record] + existing).prefix(10))
        if let data = try? JSONEncoder().encode(updated) {
            defaults.set(data, forKey: Keys.recentProjectsJson)
        }
        return updated
    }

    func clearRecentProjects() {
        defaults.removeObject(forKey: Keys.recentProjectsJson)
    }
}
