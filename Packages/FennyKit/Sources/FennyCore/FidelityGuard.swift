import Foundation

/// Decides whether an LLM cleanup result is a faithful rendering of the rule-cleaned source.
/// Anything that adds meaning, drops too much, or looks like an assistant reply is rejected
/// and the caller falls back to the rule-cleaned text.
public struct FidelityGuard: Sendable {
    public struct Config: Sendable, Equatable {
        /// Candidate character length must be within [min, max] × source length.
        public var minLengthRatio: Double = 0.5
        public var maxLengthRatio: Double = 1.3
        /// Word-level Levenshtein similarity (1 − distance / max length) must be ≥ this.
        public var minSimilarity: Double = 0.6
        /// More than this many content words absent from the source → reject.
        public var maxNewContentWords: Int = 1
        public init() {}
    }

    public enum Reason: Sendable, Equatable, CustomStringConvertible {
        case empty
        case assistantAnswer
        case lengthRatio(Double)
        case lowSimilarity(Double)
        case newWords([String])

        public var description: String {
            switch self {
            case .empty: "empty output"
            case .assistantAnswer: "looks like an assistant answer"
            case .lengthRatio(let r): "length ratio \(String(format: "%.2f", r)) out of range"
            case .lowSimilarity(let s): "word similarity \(String(format: "%.2f", s)) too low"
            case .newWords(let w): "new content words: \(w.joined(separator: ", "))"
            }
        }
    }

    public enum Verdict: Sendable, Equatable {
        case accepted
        case rejected(Reason)

        public var isAccepted: Bool { self == .accepted }
        /// Human-readable reason for logging; nil when accepted.
        public var reason: String? {
            if case .rejected(let r) = self { return r.description }
            return nil
        }
    }

    public let config: Config
    private let replacer: VocabularyReplacer
    private let allowedTerms: Set<String>

    public init(config: Config = Config(), vocabulary: Vocabulary = .empty) {
        self.config = config
        self.replacer = vocabulary.makeReplacer()
        var terms = Set<String>()
        for entry in vocabulary.entries {
            for token in Self.tokenize(entry.canonical) { terms.insert(token) }
            for alias in entry.aliases { for token in Self.tokenize(alias) { terms.insert(token) } }
        }
        self.allowedTerms = terms
    }

    public func evaluate(source: String, candidate: String) -> Verdict {
        let candidateText = candidate.trimmed
        guard !candidateText.isEmpty else { return .rejected(.empty) }

        let sourceText = replacer.apply(to: source).trimmed
        if Self.looksLikeAssistantAnswer(candidate: candidateText, source: sourceText) {
            return .rejected(.assistantAnswer)
        }

        let ratio = Double(candidateText.count) / Double(max(sourceText.count, 1))
        if ratio < config.minLengthRatio || ratio > config.maxLengthRatio {
            return .rejected(.lengthRatio(ratio))
        }

        let sourceWords = Self.tokenize(sourceText)
        let candidateWords = Self.tokenize(candidateText)
        let similarity = Self.wordSimilarity(sourceWords, candidateWords)
        if similarity < config.minSimilarity {
            return .rejected(.lowSimilarity(similarity))
        }

        let newWords = Self.newContentWords(source: sourceWords, candidate: candidateWords, allowed: allowedTerms)
        if newWords.contains(where: Self.criticalWords.contains) || newWords.count > config.maxNewContentWords {
            return .rejected(.newWords(newWords))
        }
        return .accepted
    }

    // MARK: - Metrics

    /// Lower-cased, ё→е, letters/digits only.
    static func tokenize(_ text: String) -> [String] {
        text.wordKey
            .split { !($0.isLetter || $0.isNumber) }
            .map(String.init)
    }

    /// 1 − Levenshtein(words) / max(count). Both empty → 1.
    public static func wordSimilarity(_ a: [String], _ b: [String]) -> Double {
        let n = a.count, m = b.count
        if n == 0 && m == 0 { return 1 }
        if n == 0 || m == 0 { return 0 }
        var previous = Array(0...m)
        var current = [Int](repeating: 0, count: m + 1)
        for i in 1...n {
            current[0] = i
            for j in 1...m {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
            }
            swap(&previous, &current)
        }
        return 1 - Double(previous[m]) / Double(max(n, m))
    }

    /// Function words the LLM may legitimately insert while fixing grammar.
    private static let stopWords: Set<String> = [
        "и", "а", "но", "в", "во", "на", "с", "со", "к", "ко", "по", "за", "из", "у", "о", "об", "от", "до",
        "для", "же", "ли", "бы", "то", "что", "как", "это",
        "the", "a", "an", "to", "of", "in", "on", "at", "and", "or", "is", "are", "be", "it", "that",
    ]

    /// Words whose insertion flips meaning; one is enough to reject.
    private static let criticalWords: Set<String> = [
        "не", "ни", "нет", "никогда", "нельзя", "not", "no", "never", "don't", "dont", "doesn't", "cannot", "can't",
    ]

    static func newContentWords(source: [String], candidate: [String], allowed: Set<String>) -> [String] {
        let sourceSet = Set(source)
        var seen = Set<String>()
        var result: [String] = []
        for word in candidate where !sourceSet.contains(word) && !seen.contains(word) {
            seen.insert(word)
            if criticalWords.contains(word) { result.append(word); continue }
            if stopWords.contains(word) || allowed.contains(word) { continue }
            if word.allSatisfy(\.isNumber) && word.count <= 2 { continue } // "три" → "3" style normalization
            if sourceSet.contains(where: { isInflection(word, of: $0) }) { continue }
            result.append(word)
        }
        return result
    }

    /// Crude stemming: a shared prefix of ≥4 characters covering ≥60% of the shorter word.
    static func isInflection(_ a: String, of b: String) -> Bool {
        let shorter = min(a.count, b.count)
        guard shorter >= 4 else { return false }
        let prefix = zip(a, b).prefix { $0 == $1 }.count
        return prefix >= 4 && Double(prefix) >= 0.6 * Double(shorter)
    }

    private static let answerPrefixes = [
        "конечно", "разумеется", "вот исправленн", "вот очищенн", "вот текст", "вот ваш", "вот твой",
        "исправленный текст", "очищенный текст", "я не могу", "к сожалению", "извините",
        "sure", "certainly", "of course", "here is", "here's", "here are", "cleaned text", "corrected text",
        "as an ai", "i can't", "i cannot", "sorry",
    ]

    static func looksLikeAssistantAnswer(candidate: String, source: String) -> Bool {
        if candidate.contains("```") && !source.contains("```") { return true }
        let c = candidate.lowercased(), s = source.lowercased()
        return answerPrefixes.contains { c.hasPrefix($0) && !s.hasPrefix($0) }
    }
}
