import Foundation
import Observation

/// Persists the user's dictionary as JSON (`vocabulary.json` in the given directory) and
/// combines it with the built-in developer glossary.
@MainActor @Observable
public final class VocabularyStore {
    public var userVocabulary: Vocabulary
    public var includesDefaultGlossary: Bool
    public let fileURL: URL
    private let builtIn: Vocabulary

    private struct Snapshot: Codable {
        var includesDefaultGlossary: Bool
        var entries: [VocabularyEntry]
    }

    public init(directory: URL = FennyPaths.applicationSupport, builtIn: Vocabulary = .defaultDeveloperGlossary) {
        self.fileURL = directory.appendingPathComponent("vocabulary.json")
        self.builtIn = builtIn
        if let snapshot = JSONFile.read(Snapshot.self, from: fileURL) {
            userVocabulary = Vocabulary(entries: snapshot.entries)
            includesDefaultGlossary = snapshot.includesDefaultGlossary
        } else {
            userVocabulary = .empty
            includesDefaultGlossary = true
        }
    }

    /// Built-in glossary (if enabled) overridden by user entries.
    public var effectiveVocabulary: Vocabulary {
        includesDefaultGlossary ? builtIn.merging(userVocabulary) : userVocabulary
    }

    public func add(_ entry: VocabularyEntry) {
        userVocabulary.entries.append(entry)
    }

    public func update(_ entry: VocabularyEntry) {
        if let i = userVocabulary.entries.firstIndex(where: { $0.id == entry.id }) {
            userVocabulary.entries[i] = entry
        } else {
            userVocabulary.entries.append(entry)
        }
    }

    /// Learn-from-corrections: adds `alias` to the user entry for `canonical` (or a new entry).
    /// Like `add`, it does not save; call `save()` afterwards. Returns what was added (nil: nothing).
    @discardableResult
    public func learn(alias: String, canonical: String) -> VocabularyLearnChange? {
        userVocabulary.learn(alias: alias, canonical: canonical)
    }

    /// Takes back a `learn` («Отменить»). Does not save.
    public func unlearn(_ change: VocabularyLearnChange) {
        userVocabulary.unlearn(change)
    }

    public func remove(id: UUID) {
        userVocabulary.entries.removeAll { $0.id == id }
    }

    public func save() throws {
        try JSONFile.write(Snapshot(includesDefaultGlossary: includesDefaultGlossary, entries: userVocabulary.entries), to: fileURL)
    }
}
