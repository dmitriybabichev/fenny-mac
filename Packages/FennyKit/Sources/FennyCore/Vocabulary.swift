import Foundation

/// One user-dictionary entry: the canonical spelling plus the forms ASR tends to produce.
public struct VocabularyEntry: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: UUID
    public var canonical: String
    public var aliases: [String]

    public init(id: UUID = UUID(), canonical: String, aliases: [String] = []) {
        self.id = id
        self.canonical = canonical
        self.aliases = aliases
    }

    enum CodingKeys: String, CodingKey { case id, canonical, aliases }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        canonical = try c.decode(String.self, forKey: .canonical)
        aliases = try c.decodeIfPresent([String].self, forKey: .aliases) ?? []
    }
}

/// A set of dictionary entries. Replaces spoken/transliterated forms with the canonical
/// spelling and exposes `terms` for ASR prompt biasing.
public struct Vocabulary: Codable, Sendable, Equatable {
    public var entries: [VocabularyEntry]

    public init(entries: [VocabularyEntry] = []) { self.entries = entries }

    public static let empty = Vocabulary()

    /// Canonical spellings, in entry order (for `DictationContext.vocabulary`).
    public var terms: [String] { entries.map(\.canonical) }

    /// Entries of `other` with the same canonical (case-insensitive) take over the entry and
    /// union the aliases; new canonicals are appended.
    public func merging(_ other: Vocabulary) -> Vocabulary {
        var result = entries
        var indexByCanonical: [String: Int] = [:]
        for (i, entry) in result.enumerated() { indexByCanonical[entry.canonical.lowercased()] = i }
        for entry in other.entries {
            if let i = indexByCanonical[entry.canonical.lowercased()] {
                var merged = entry
                for alias in result[i].aliases where !merged.aliases.contains(where: { $0.lowercased() == alias.lowercased() }) {
                    merged.aliases.append(alias)
                }
                result[i] = merged
            } else {
                indexByCanonical[entry.canonical.lowercased()] = result.count
                result.append(entry)
            }
        }
        return Vocabulary(entries: result)
    }

    /// Convenience; compiles the matcher every call. Hot paths should cache `makeReplacer()`.
    public func apply(to text: String) -> String { makeReplacer().apply(to: text) }

    public func makeReplacer() -> VocabularyReplacer { VocabularyReplacer(vocabulary: self) }

    /// Learn-from-corrections: appends `alias` to the entry whose canonical equals
    /// `canonical` (case-insensitive, ё≈е) if it is missing there; otherwise adds a new entry.
    public func learning(alias: String, canonical: String) -> Vocabulary {
        var copy = self
        copy.learn(alias: alias, canonical: canonical)
        return copy
    }

    /// Like `learning`, in place; returns exactly what was added (for undo), nil when nothing changed.
    @discardableResult
    public mutating func learn(alias: String, canonical: String) -> VocabularyLearnChange? {
        let alias = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        let canonical = canonical.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !alias.isEmpty, !canonical.isEmpty else { return nil }
        let key = VocabularyReplacer.normalize(canonical)
        if let i = entries.firstIndex(where: { VocabularyReplacer.normalize($0.canonical) == key }) {
            let aliasKey = VocabularyReplacer.normalize(alias)
            guard !entries[i].aliases.contains(where: { VocabularyReplacer.normalize($0) == aliasKey }) else { return nil }
            entries[i].aliases.append(alias)
            return .addedAlias(entryID: entries[i].id, alias: alias)
        }
        let entry = VocabularyEntry(canonical: canonical, aliases: [alias])
        entries.append(entry)
        return .createdEntry(entryID: entry.id)
    }

    /// Takes back what `learn` added: the alias (only that one), or the whole entry it created.
    /// Edits the user made meanwhile to other aliases or entries stay.
    public mutating func unlearn(_ change: VocabularyLearnChange) {
        switch change {
        case .createdEntry(let id):
            entries.removeAll { $0.id == id }
        case .addedAlias(let id, let alias):
            guard let i = entries.firstIndex(where: { $0.id == id }),
                  let a = entries[i].aliases.lastIndex(of: alias) else { return }
            entries[i].aliases.remove(at: a)
        }
    }

    /// True when `new` is a canonical here and `old` already one of its aliases (case-insensitive, ё≈е).
    public func knowsCorrection(old: String, new: String) -> Bool {
        let oldKey = VocabularyReplacer.normalize(old)
        let newKey = VocabularyReplacer.normalize(new)
        return entries.contains { entry in
            VocabularyReplacer.normalize(entry.canonical) == newKey
                && entry.aliases.contains { VocabularyReplacer.normalize($0) == oldKey }
        }
    }

    /// True when `word` (case-insensitive) is a canonical term or one of its tokens.
    public func isTerm(_ word: String) -> Bool {
        let w = word.lowercased()
        return entries.contains { $0.canonical.lowercased() == w }
    }
}

/// Compiled whole-word, case-insensitive alias → canonical replacer.
public struct VocabularyReplacer: Sendable {
    private let regex: RegexBox?
    private let canonicalByKey: [String: String]

    public init(vocabulary: Vocabulary) {
        var pairs: [(key: String, pattern: String, canonical: String)] = []
        for entry in vocabulary.entries {
            for alias in entry.aliases {
                let key = Self.normalize(alias)
                guard !key.isEmpty else { continue }
                let pattern = key.split(separator: " ")
                    .map { Self.patternForWord(String($0)) }
                    .joined(separator: "\\s+")
                pairs.append((key, pattern, entry.canonical))
            }
        }
        // Longest alias first so "гит пуш" wins over "гит".
        pairs.sort { $0.key.count > $1.key.count }
        var map: [String: String] = [:]
        for pair in pairs where map[pair.key] == nil { map[pair.key] = pair.canonical }
        canonicalByKey = map

        guard !pairs.isEmpty else { regex = nil; return }
        let alternatives = pairs.map(\.pattern).joined(separator: "|")
        let pattern = "(?<![\\p{L}\\p{M}\\p{N}_])(?:\(alternatives))(?![\\p{L}\\p{M}\\p{N}_])"
        regex = RegexBox(try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive]))
    }

    public var isEmpty: Bool { regex == nil }

    public func apply(to text: String) -> String {
        guard let regex = regex?.value else { return text }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        var result = ""
        var cursor = 0
        for match in matches {
            result += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let matched = ns.substring(with: match.range)
            let key = Self.normalize(matched)
            // A capitalized «Кафка» / «Джейсон» is the writer / the name, not the product.
            if Vocabulary.lowercaseOnlyAliases.contains(key), matched.first?.isUppercase == true {
                result += matched
            } else {
                result += canonicalByKey[key] ?? matched
            }
            cursor = match.range.location + match.range.length
        }
        result += ns.substring(from: cursor)
        return result
    }

    /// Lower-cased, ё→е, whitespace collapsed to single spaces.
    static func normalize(_ s: String) -> String {
        s.lowercased()
            .replacingOccurrences(of: "ё", with: "е")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func patternForWord(_ word: String) -> String {
        // Escape, then let "е" also match "ё" (normalize already folded ё → е).
        NSRegularExpression.escapedPattern(for: word).replacingOccurrences(of: "е", with: "[её]")
    }
}

/// NSRegularExpression is immutable and thread-safe but not marked Sendable on every SDK.
final class RegexBox: @unchecked Sendable {
    let value: NSRegularExpression
    init(_ value: NSRegularExpression) { self.value = value }
}

/// What `Vocabulary.learn` added, so it can be taken back exactly («Отменить» in the HUD).
public enum VocabularyLearnChange: Sendable, Equatable, Hashable {
    /// `alias` was appended to the existing entry `entryID`.
    case addedAlias(entryID: UUID, alias: String)
    /// A new entry `entryID` was created for the word.
    case createdEntry(entryID: UUID)
}
