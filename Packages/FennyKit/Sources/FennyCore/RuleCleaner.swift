import Foundation

/// Fast, deterministic cleanup: vocabulary replacements, filler removal, stutter collapsing,
/// explicit self-corrections, punctuation/capitalization. Runs before the LLM and serves as
/// the fallback whenever the LLM is unavailable or its output fails the fidelity guard.
///
/// Guiding rule: never drop meaningful content. Every rule is conservative; what it does not
/// recognise with certainty it leaves alone.
public struct RuleCleaner: TextCleaner, Sendable {
    public let vocabulary: Vocabulary
    private let replacer: VocabularyReplacer

    public init(vocabulary: Vocabulary = .empty) {
        self.vocabulary = vocabulary
        self.replacer = vocabulary.makeReplacer()
    }

    public func clean(_ text: String, context: DictationContext) async throws -> String {
        cleanSync(text, languages: DictationLanguages.candidates(for: context))
    }

    /// `languages`: the user's dictation languages (Whisper codes) — a few fillers are real words in some
    /// languages ("um" in German and Portuguese). Empty = unknown (Russian/English rules).
    public func cleanSync(_ input: String, languages: [String] = []) -> String {
        var text = replacer.apply(to: input)
        text = TextFormatter.normalize(text)
        guard !text.isEmpty else { return "" }
        text = FillerRemover.apply(text, languages: languages)
        text = TextFormatter.normalize(text)
        text = RepetitionCollapser.apply(text)
        text = SelfCorrection.apply(text)
        text = TextFormatter.normalize(text)
        guard !text.isEmpty else { return "" }
        text = TextFormatter.capitalizeSentenceStarts(text, vocabulary: vocabulary)
        text = TextFormatter.ensureTerminalPunctuation(text)
        return text
    }
}
