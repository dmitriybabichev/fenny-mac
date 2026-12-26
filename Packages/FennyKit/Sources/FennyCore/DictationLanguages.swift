import Foundation

/// «Мои языки»: which languages dictation listens for. One language → Whisper is told it; several →
/// Whisper detects among them only (detection among all of its ~100 languages mistakes accented
/// English for Dutch and the like). Pure, so the settings migration and defaults are unit-tested.
public enum DictationLanguages {
    /// Default for a new install: the Mac's preferred languages that Fenny supports, plus English
    /// (most people dictate English terms, and English is the safe fallback). Order: supported order.
    public static func defaultSet(preferredLanguages: [String] = systemPreferredLanguages()) -> [DictationLanguage] {
        let preferred = Set(preferredLanguages.compactMap { code(of: $0) })
        let picked = DictationLanguage.supported.filter { $0 == .en || preferred.contains($0.rawValue) }
        return picked.isEmpty ? [.en] : picked
    }

    /// The set from an older single-choice setting: Auto (or nothing stored) meant «Russian or English», so
    /// it keeps both, plus the Mac's own languages; a language → just it.
    public static func migrate(_ legacy: DictationLanguage?,
                               preferredLanguages: [String] = systemPreferredLanguages()) -> [DictationLanguage] {
        guard let legacy, legacy != .auto else {
            return sanitize([.ru, .en] + defaultSet(preferredLanguages: preferredLanguages))
        }
        return [legacy]
    }

    /// The Mac's languages from System Settings (the global domain). `Locale.preferredLanguages` reads the
    /// app's own domain, where Fenny's interface-language choice overrides `AppleLanguages` (e.g. ["en"]).
    public static func systemPreferredLanguages() -> [String] {
        let global = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleLanguages"]
        return (global as? [String]) ?? Locale.preferredLanguages
    }

    /// «Мои языки» from a stored settings file: the `languages` codes when present (unknown codes are
    /// skipped, so a newer build's language doesn't reset the set), else migrated from the old `language`.
    public static func fromStored(codes: [String]?, legacy: String?,
                                  preferredLanguages: [String] = systemPreferredLanguages()) -> [DictationLanguage] {
        if let codes { return sanitize(codes.compactMap(DictationLanguage.init(rawValue:))) }
        return migrate(legacy.flatMap(DictationLanguage.init(rawValue:)), preferredLanguages: preferredLanguages)
    }

    /// Supported languages only, de-duplicated, in display order; never empty (falls back to English).
    public static func sanitize(_ languages: [DictationLanguage]) -> [DictationLanguage] {
        let set = Set(languages)
        let clean = DictationLanguage.supported.filter { set.contains($0) }
        return clean.isEmpty ? [.en] : clean
    }

    /// The closest single-choice value, written next to the set so an older build reading the settings
    /// file still understands it (it only knows auto/ru/en).
    public static func legacyValue(for languages: [DictationLanguage]) -> DictationLanguage {
        if languages.count == 1, let only = languages.first, only == .ru || only == .en { return only }
        return .auto
    }

    /// Whisper language codes to detect among for a dictation context (never empty).
    public static func candidates(for context: DictationContext) -> [String] {
        if !context.languages.isEmpty { return sanitize(context.languages).map(\.rawValue) }
        switch context.language {
        case .auto: return ["ru", "en"]
        default: return [context.language.rawValue]
        }
    }

    /// "pt-BR" / "de_DE" / "en" → the supported language, if any.
    static func code(of identifier: String) -> String? {
        let base = identifier.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map { String($0).lowercased() }
        guard let base, let language = DictationLanguage(rawValue: base), DictationLanguage.supported.contains(language) else {
            return nil
        }
        return language.rawValue
    }
}
