import Foundation

/// What the pipeline did for one utterance — for logging and history.
public struct CleaningResult: Sendable, Equatable {
    public enum FallbackReason: Sendable, Equatable {
        case timeout
        case error(String)
        case rejected(FidelityGuard.Reason)
    }

    public enum Path: Sendable, Equatable {
        /// No LLM configured.
        case rules
        /// Input too short to bother the LLM.
        case rulesShortInput
        /// LLM output accepted by the fidelity guard.
        case llm
        /// LLM was tried; rule output used instead.
        case fallback(FallbackReason)
    }

    public var text: String
    public var ruleText: String
    public var llmText: String?
    public var path: Path
    public var ruleDuration: Duration
    public var llmDuration: Duration?

    /// Short label for logs/history, e.g. "llm", "fallback(timeout)".
    public var pathLabel: String {
        switch path {
        case .rules: "rules"
        case .rulesShortInput: "rules(short)"
        case .llm: "llm"
        case .fallback(.timeout): "fallback(timeout)"
        case .fallback(.error(let e)): "fallback(error: \(e))"
        case .fallback(.rejected(let r)): "fallback(rejected: \(r))"
        }
    }
}

/// RuleCleaner → optional LLM cleaner (with timeout) → FidelityGuard, falling back to the
/// rule result whenever the LLM is missing, slow, failing or unfaithful.
public final class CleaningPipeline: TextCleaner, Sendable {
    public let rules: RuleCleaner
    public let llm: (any TextCleaner)?
    public let fidelityGuard: FidelityGuard
    public let timeout: Duration
    /// Inputs with fewer words than this skip the LLM; rules are enough for them.
    public let minWordsForLLM: Int

    public init(rules: RuleCleaner,
                llm: (any TextCleaner)? = nil,
                guard fidelityGuard: FidelityGuard,
                timeout: Duration = .milliseconds(1500),
                minWordsForLLM: Int = 4) {
        self.rules = rules
        self.llm = llm
        self.fidelityGuard = fidelityGuard
        self.timeout = timeout
        self.minWordsForLLM = minWordsForLLM
    }

    public func clean(_ text: String, context: DictationContext) async throws -> String {
        await cleanDetailed(text, context: context).text
    }

    public func cleanDetailed(_ text: String, context: DictationContext) async -> CleaningResult {
        let clock = ContinuousClock()
        let ruleStart = clock.now
        let ruleText = rules.cleanSync(text, languages: DictationLanguages.candidates(for: context))
        var result = CleaningResult(text: ruleText, ruleText: ruleText, llmText: nil,
                                    path: .rules, ruleDuration: clock.now - ruleStart, llmDuration: nil)

        guard let llm, !ruleText.isEmpty else { return result }
        guard ruleText.words.count >= minWordsForLLM else {
            result.path = .rulesShortInput
            return result
        }

        let llmStart = clock.now
        let outcome: Result<String, Error>
        do {
            outcome = .success(try await withTimeout(timeout) { try await llm.clean(ruleText, context: context) })
        } catch {
            outcome = .failure(error)
        }
        result.llmDuration = clock.now - llmStart

        switch outcome {
        case .success(let candidate):
            result.llmText = candidate
            switch fidelityGuard.evaluate(source: ruleText, candidate: candidate) {
            case .accepted:
                result.text = candidate.trimmed
                result.path = .llm
            case .rejected(let reason):
                result.path = .fallback(.rejected(reason))
            }
        case .failure(is TimeoutError):
            result.path = .fallback(.timeout)
        case .failure(let error):
            result.path = .fallback(.error(String(describing: error)))
        }
        return result
    }
}

struct TimeoutError: Error {}

/// Runs `operation`, throwing `TimeoutError` (and cancelling it) if it exceeds `timeout`.
func withTimeout<T: Sendable>(_ timeout: Duration,
                              _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(for: timeout)
            throw TimeoutError()
        }
        guard let first = try await group.next() else { throw TimeoutError() }
        group.cancelAll()
        return first
    }
}
