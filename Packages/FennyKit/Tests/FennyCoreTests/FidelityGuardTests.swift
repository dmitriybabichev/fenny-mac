import Testing
@testable import FennyCore

@Suite struct FidelityGuardTests {
    let guardian = FidelityGuard()

    private func verdict(_ source: String, _ candidate: String) -> FidelityGuard.Verdict {
        guardian.evaluate(source: source, candidate: candidate)
    }

    @Test func acceptsIdenticalAndPunctuationOnlyChanges() {
        #expect(verdict("сделай рефакторинг функции", "Сделай рефакторинг функции.") == .accepted)
        #expect(verdict("я думаю что это работает", "Я думаю, что это работает.") == .accepted)
    }

    @Test func acceptsFillerRemovalAndSmallInflectionChanges() {
        let source = "Ну я думаю что надо как бы переписать эту функцию на свифт"
        #expect(verdict(source, "Я думаю, что надо переписать эту функцию на Swift.") == .accepted)
        #expect(verdict("сделай рефакторинг функция", "Сделай рефакторинг функции.") == .accepted)
    }

    @Test func rejectsEmpty() {
        #expect(verdict("что-то сказал", "") == .rejected(.empty))
        #expect(verdict("что-то сказал", "  \n ") == .rejected(.empty))
    }

    @Test func rejectsLengthOutsideRatio() {
        let source = "раз два три четыре пять шесть семь восемь девять десять"
        if case .rejected(.lengthRatio) = verdict(source, "раз два") {} else { Issue.record("expected lengthRatio reject") }
        if case .rejected(.lengthRatio) = verdict(source, source + " " + source) {} else { Issue.record("expected lengthRatio reject") }
    }

    @Test func rejectsLowSimilarity() {
        let source = "сделай рефакторинг функции загрузки и добавь тесты"
        let candidate = "напиши письмо бабушке про погоду в деревне"
        if case .rejected(.lowSimilarity) = verdict(source, candidate) {} else { Issue.record("expected lowSimilarity reject") }
    }

    @Test func rejectsHallucinatedContentWords() {
        let source = "сделай пожалуйста рефакторинг функции загрузки файлов в этом модуле и добавь тесты для неё"
        let candidate = "Сделай, пожалуйста, рефакторинг функции загрузки файлов в этом модуле, добавь тесты для неё и обнови документацию."
        if case .rejected(.newWords(let words)) = verdict(source, candidate) {
            #expect(words.contains("документацию"))
        } else {
            Issue.record("expected newWords reject")
        }
    }

    @Test func rejectsInsertedNegation() {
        let source = "запусти тесты перед коммитом"
        if case .rejected(.newWords(let words)) = verdict(source, "Не запускай тесты перед коммитом.") {
            #expect(words.contains("не"))
        } else {
            Issue.record("expected newWords reject for negation")
        }
    }

    @Test func allowsVocabularyCanonicalForms() {
        let vocab = Vocabulary(entries: [
            VocabularyEntry(canonical: "Kubernetes", aliases: ["кубернетис"]),
            VocabularyEntry(canonical: "git push", aliases: ["гит пуш"]),
        ])
        let g = FidelityGuard(vocabulary: vocab)
        #expect(g.evaluate(source: "задеплой это в кубернетис и сделай гит пуш", candidate: "Задеплой это в Kubernetes и сделай git push.") == .accepted)
    }

    @Test func rejectsAssistantAnswers() {
        let source = "напиши функцию которая складывает два числа"
        #expect(verdict(source, "Конечно! Вот функция, которая складывает два числа.") == .rejected(.assistantAnswer))
        #expect(verdict(source, "Sure, here is the function that adds two numbers.") == .rejected(.assistantAnswer))
        #expect(verdict(source, "Вот исправленный текст: напиши функцию, которая складывает два числа.") == .rejected(.assistantAnswer))
        #expect(verdict(source, "Напиши функцию, которая складывает два числа:\n```swift\nfunc add() {}\n```") == .rejected(.assistantAnswer))
    }

    @Test func userMaySayKonechno() {
        #expect(verdict("конечно давай сделаем это завтра", "Конечно, давай сделаем это завтра.") == .accepted)
    }

    @Test func thresholdsAreConfigurable() {
        var config = FidelityGuard.Config()
        config.minSimilarity = 0.99
        let strict = FidelityGuard(config: config)
        if case .rejected(.lowSimilarity) = strict.evaluate(source: "один два три четыре", candidate: "один два три пять") {} else {
            Issue.record("expected strict reject")
        }
    }

    @Test func wordSimilarityMetric() {
        #expect(FidelityGuard.wordSimilarity(["a", "b", "c"], ["a", "b", "c"]) == 1)
        #expect(FidelityGuard.wordSimilarity(["a", "b", "c", "d"], ["a", "b", "x", "d"]) == 0.75)
        #expect(FidelityGuard.wordSimilarity([], []) == 1)
        #expect(FidelityGuard.wordSimilarity(["a"], []) == 0)
    }
}
