import AppKit

/// The spelling gate's dictionary for learn-from-corrections:
/// is a word a real word in one of the user's dictation languages? Uses the system spell checker,
/// read-only — never `learnWord`. A Cyrillic word is checked against "ru"; a Latin-script one against
/// each Latin-script language the user dictates in (en, es, de, fr, pt) and counts as known if any accepts
/// it. A language the system has no dictionary for is skipped: better to offer a fix than to silently
/// never learn. Words are never logged.
@MainActor
public final class SpellingDictionary {
    public static let shared = SpellingDictionary()

    /// The user's dictation languages (Whisper codes); the app keeps this in sync with «Мои языки».
    public var languages: [String] = ["ru", "en"]

    private let checker: NSSpellChecker
    private lazy var available = Set(checker.availableLanguages)
    private lazy var documentTag = NSSpellChecker.uniqueSpellDocumentTag()

    public init(checker: NSSpellChecker = .shared) {
        self.checker = checker
    }

    /// True when the word is spelled correctly in one of the user's languages that use its alphabet.
    public func isKnown(_ word: String) -> Bool {
        let hasCyrillic = word.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
        let hasLatin = word.unicodeScalars.contains {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || (0xC0...0x24F).contains($0.value)
        }
        // Mixed or neither alphabet: not a dictionary word.
        guard hasCyrillic != hasLatin else { return false }
        let candidates = hasCyrillic ? ["ru"] : Self.latinLanguages.filter { languages.contains($0) || $0 == "en" }
        return candidates.contains { code in resolve(code).map { check(word, language: $0) } ?? false }
    }

    /// The system's dictionary name for a language code: "pt" may only exist as "pt_BR" / "pt_PT".
    private func resolve(_ code: String) -> String? {
        if available.contains(code) { return code }
        return available.sorted().first { $0.hasPrefix(code + "_") || $0.hasPrefix(code + "-") }
    }

    static let latinLanguages = ["en", "es", "de", "fr", "pt"]

    private func check(_ word: String, language: String) -> Bool {
        let length = (word as NSString).length
        guard length > 0 else { return false }
        // `check(_:range:types:options:…)` with the language's orthography: stricter for Russian names than
        // `checkSpelling(of:…)` (which accepts «Киря», «Феня»), same for real word forms.
        let results = checker.check(
            word, range: NSRange(location: 0, length: length),
            types: NSTextCheckingResult.CheckingType.spelling.rawValue,
            options: [.orthography: NSOrthography.defaultOrthography(forLanguage: language)],
            inSpellDocumentWithTag: documentTag, orthography: nil, wordCount: nil)
        return results.isEmpty
    }
}
