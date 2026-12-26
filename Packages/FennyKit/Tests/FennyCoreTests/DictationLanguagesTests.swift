import Foundation
import Testing
@testable import FennyCore

/// «Мои языки»: defaults, migration from the old single choice, and what Whisper is asked to detect among.
@Suite struct DictationLanguagesTests {
    @Test func defaultSetFollowsTheMacLanguagesPlusEnglish() {
        #expect(DictationLanguages.defaultSet(preferredLanguages: ["ru-RU", "en-US"]) == [.en, .ru])
        #expect(DictationLanguages.defaultSet(preferredLanguages: ["de-DE"]) == [.en, .de])
        #expect(DictationLanguages.defaultSet(preferredLanguages: ["pt-BR", "es_ES", "fr"]) == [.en, .es, .fr, .pt])
        // Unsupported or empty → English only.
        #expect(DictationLanguages.defaultSet(preferredLanguages: ["ja-JP"]) == [.en])
        #expect(DictationLanguages.defaultSet(preferredLanguages: []) == [.en])
    }

    @Test func migratesTheOldSingleChoice() {
        #expect(DictationLanguages.migrate(.ru, preferredLanguages: ["en"]) == [.ru])
        #expect(DictationLanguages.migrate(.en, preferredLanguages: ["ru"]) == [.en])
        #expect(DictationLanguages.migrate(.auto, preferredLanguages: ["ru-RU"]) == [.en, .ru])
        #expect(DictationLanguages.migrate(.auto, preferredLanguages: ["en-US"]) == [.en, .ru])
        #expect(DictationLanguages.migrate(nil, preferredLanguages: ["fr-FR"]) == [.en, .fr, .ru])
    }

    @Test func sanitizeKeepsSupportedOrderAndNeverEmpty() {
        #expect(DictationLanguages.sanitize([.ru, .en, .ru]) == [.en, .ru])
        #expect(DictationLanguages.sanitize([.auto]) == [.en])
        #expect(DictationLanguages.sanitize([]) == [.en])
    }

    @Test func legacyValueOnlyUsesWhatOldBuildsKnow() {
        #expect(DictationLanguages.legacyValue(for: [.ru]) == .ru)
        #expect(DictationLanguages.legacyValue(for: [.en]) == .en)
        #expect(DictationLanguages.legacyValue(for: [.es]) == .auto)
        #expect(DictationLanguages.legacyValue(for: [.en, .ru]) == .auto)
    }

    @Test func candidatesForWhisper() {
        #expect(DictationLanguages.candidates(for: DictationContext(languages: [.es, .en])) == ["en", "es"])
        #expect(DictationLanguages.candidates(for: DictationContext(languages: [.de])) == ["de"])
        // No set: the legacy single choice.
        #expect(DictationLanguages.candidates(for: DictationContext(language: .auto)) == ["ru", "en"])
        #expect(DictationLanguages.candidates(for: DictationContext(language: .en)) == ["en"])
    }

    @Test func insightsSummaryFoldsOldDaysIntoLanguages() {
        var old = InsightsDay(date: "2026-11-01")
        old.dictations = 3
        old.russian = 1
        old.english = 1
        old.mixed = 1
        var new = InsightsDay(date: "2026-11-02")
        new.dictations = 2
        new.languages = ["es": 1, "en": 1]
        let summary = InsightsSummary(days: [old, new], now: Date(timeIntervalSince1970: 1_793_000_000))
        #expect(summary.languages == ["ru": 1, "en": 2, "mixed": 1, "es": 1])
    }
}

/// Old settings files (AppSettings JSON before «Мои языки») → the language set, as the app decodes them.
@Suite struct StoredLanguagesTests {
    private func set(_ json: String, preferred: [String]) throws -> [DictationLanguage] {
        let object = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        return DictationLanguages.fromStored(codes: object["languages"] as? [String], legacy: object["language"] as? String,
                                             preferredLanguages: preferred)
    }

    @Test func oldSingleChoice() throws {
        // Auto meant «Russian or English»: both stay, plus the Mac's languages.
        #expect(try set(#"{"hotkey":"fn","language":"auto"}"#, preferred: ["de-DE"]) == [.en, .de, .ru])
        #expect(try set(#"{"language":"auto"}"#, preferred: ["en-US"]) == [.en, .ru])
        #expect(try set(#"{"language":"ru"}"#, preferred: ["en-US"]) == [.ru])
        #expect(try set(#"{"language":"en"}"#, preferred: ["ru-RU"]) == [.en])
        // Nothing stored at all: treated like Auto.
        #expect(try set(#"{"hotkey":"fn"}"#, preferred: ["fr-FR"]) == [.en, .fr, .ru])
    }

    @Test func storedSetWins() throws {
        #expect(try set(#"{"language":"auto","languages":["es","en"]}"#, preferred: ["ru"]) == [.en, .es])
        // A newer build's unknown code is skipped, not a reset.
        #expect(try set(#"{"languages":["ja","de"]}"#, preferred: ["ru"]) == [.de])
        #expect(try set(#"{"languages":[]}"#, preferred: ["ru"]) == [.en])
    }
}
