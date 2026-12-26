import Foundation

/// UI language choice (Settings › General). Russian is the development language; English is the
/// only other localization. Stored the standard way — the app-domain `AppleLanguages` default —
/// so Bundle/SwiftUI/Foundation all pick it up on the next launch without custom lookup code.
enum InterfaceLanguage: String, CaseIterable, Identifiable, Sendable {
    case system, en, ru

    var id: String { rawValue }

    /// Language names stay in their own language (like macOS does), so a user who can't read the
    /// current UI can still find theirs.
    var title: String {
        switch self {
        case .system: String(localized: "Как в системе")
        case .ru: "Русский"
        case .en: "English"
        }
    }

    private static let key = "AppleLanguages"

    /// What the user picked, read from this app's own defaults domain (not the global one).
    static var stored: InterfaceLanguage {
        guard let id = Bundle.main.bundleIdentifier,
              let languages = UserDefaults.standard.persistentDomain(forName: id)?[key] as? [String],
              let first = languages.first else { return .system }
        if first.hasPrefix("ru") { return .ru }
        if first.hasPrefix("en") { return .en }
        return .system
    }

    /// Persists the choice; it takes effect after a relaunch.
    static func store(_ language: InterfaceLanguage) {
        switch language {
        case .system: UserDefaults.standard.removeObject(forKey: key)
        case .ru: UserDefaults.standard.set(["ru"], forKey: key)
        case .en: UserDefaults.standard.set(["en"], forKey: key)
        }
    }

    /// Following the system on a Mac whose preferred languages include neither Russian nor English
    /// would fall back to the development language (Russian). English is the better guess there.
    /// Must run before anything localized is loaded: Bundle caches its language choice.
    static func applyFallbackIfNeeded() {
        let defaults = UserDefaults.standard
        let preferred = defaults.stringArray(forKey: key) ?? Locale.preferredLanguages
        let supported = preferred.contains { $0.hasPrefix("ru") || $0.hasPrefix("en") }
        guard !supported else { return }
        // Argument domain: highest priority, this process only — nothing is written to disk.
        var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        arguments[key] = ["en"]
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    }
}

extension Locale {
    /// Locale matching the language the UI is actually shown in (for formatters).
    static var interface: Locale {
        Locale(identifier: Bundle.main.preferredLocalizations.first ?? "ru")
    }
}
