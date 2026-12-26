import Testing
@testable import FennyCore

/// Test double: a TextCleaner driven by a closure, recording its inputs.
actor InputRecorder {
    var inputs: [String] = []
    func record(_ s: String) { inputs.append(s) }
}

struct ClosureCleaner: TextCleaner {
    let recorder = InputRecorder()
    let handler: @Sendable (String) async throws -> String

    func clean(_ text: String, context: DictationContext) async throws -> String {
        await recorder.record(text)
        return try await handler(text)
    }
}

struct LLMFailure: Error {}

@Suite struct CleaningPipelineTests {
    let context = DictationContext()
    let longInput = "ну, сделай рефакторинг функции загрузки файлов и добавь тесты"

    private func pipeline(llm: (any TextCleaner)?, timeout: Duration = .seconds(2)) -> CleaningPipeline {
        CleaningPipeline(rules: RuleCleaner(), llm: llm, guard: FidelityGuard(), timeout: timeout)
    }

    @Test func withoutLLMReturnsRuleResult() async {
        let result = await pipeline(llm: nil).cleanDetailed(longInput, context: context)
        #expect(result.path == .rules)
        #expect(result.text == "Сделай рефакторинг функции загрузки файлов и добавь тесты.")
        #expect(result.text == result.ruleText)
        #expect(result.llmText == nil)
    }

    @Test func skipsLLMForShortInput() async {
        let llm = ClosureCleaner { _ in "SHOULD NOT BE USED" }
        let result = await pipeline(llm: llm).cleanDetailed("ну, привет всем", context: context)
        #expect(result.path == .rulesShortInput)
        #expect(result.text == "Привет всем.")
        #expect(await llm.recorder.inputs.isEmpty)
    }

    @Test func usesAcceptedLLMOutputAndFeedsItRuleCleanedText() async {
        let llm = ClosureCleaner { text in text.replacingOccurrences(of: " и добавь", with: ", добавь") }
        let result = await pipeline(llm: llm).cleanDetailed(longInput, context: context)
        #expect(result.path == .llm)
        #expect(result.text == "Сделай рефакторинг функции загрузки файлов, добавь тесты.")
        #expect(result.llmText == result.text)
        #expect(await llm.recorder.inputs == ["Сделай рефакторинг функции загрузки файлов и добавь тесты."])
    }

    @Test func fallsBackWhenGuardRejects() async {
        let llm = ClosureCleaner { _ in "Конечно! Вот ваш текст." }
        let result = await pipeline(llm: llm).cleanDetailed(longInput, context: context)
        #expect(result.path == .fallback(.rejected(.assistantAnswer)))
        #expect(result.text == result.ruleText)
        #expect(result.llmText == "Конечно! Вот ваш текст.")
    }

    @Test func fallsBackWhenLLMThrows() async {
        let llm = ClosureCleaner { _ in throw LLMFailure() }
        let result = await pipeline(llm: llm).cleanDetailed(longInput, context: context)
        if case .fallback(.error) = result.path {} else { Issue.record("expected error fallback, got \(result.path)") }
        #expect(result.text == result.ruleText)
    }

    @Test func fallsBackOnTimeout() async {
        let llm = ClosureCleaner { text in
            try await Task.sleep(for: .seconds(10))
            return text
        }
        let clock = ContinuousClock()
        let start = clock.now
        let result = await pipeline(llm: llm, timeout: .milliseconds(50)).cleanDetailed(longInput, context: context)
        #expect(result.path == .fallback(.timeout))
        #expect(result.text == result.ruleText)
        #expect(clock.now - start < .seconds(2))
    }

    @Test func textCleanerConformanceReturnsText() async throws {
        let text = try await pipeline(llm: nil).clean(longInput, context: context)
        #expect(text == "Сделай рефакторинг функции загрузки файлов и добавь тесты.")
    }

    @Test func emptyInputSkipsEverything() async {
        let llm = ClosureCleaner { _ in "garbage" }
        let result = await pipeline(llm: llm).cleanDetailed("эээ", context: context)
        #expect(result.text == "")
        #expect(await llm.recorder.inputs.isEmpty)
    }
}
