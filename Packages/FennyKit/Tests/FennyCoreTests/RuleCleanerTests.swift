import Testing
@testable import FennyCore

@Suite struct RuleCleanerTests {
    let cleaner = RuleCleaner()

    private func clean(_ s: String) -> String { cleaner.cleanSync(s) }

    // MARK: Hesitation sounds

    @Test func removesHesitationsEverywhere() {
        #expect(clean("Эээ, я думаю, что это, э-э, нормально.") == "Я думаю, что это нормально.")
        #expect(clean("я думаю ммм что это работает") == "Я думаю что это работает.")
        #expect(clean("Um, I think, uh, this works.") == "I think this works.")
        // Both commas around a delimited filler go away: they were produced by the filler.
        #expect(clean("так, эм, сделай это") == "Так сделай это.")
    }

    @Test func doesNotTouchWordsContainingHesitationLetters() {
        #expect(clean("Эмма и Умар пошли в музей.") == "Эмма и Умар пошли в музей.")
        #expect(clean("эмоции и эмуляторы") == "Эмоции и эмуляторы.")
    }

    // MARK: Lexical fillers (Russian)

    @Test func removesSentenceInitialFillersWithComma() {
        #expect(clean("Ну, я думаю, надо переписать.") == "Я думаю, надо переписать.")
        #expect(clean("Короче, надо переписать.") == "Надо переписать.")
        #expect(clean("Значит, надо переписать.") == "Надо переписать.")
        #expect(clean("Вот, я думаю, надо переписать.") == "Я думаю, надо переписать.")
        #expect(clean("Ну вот, сделай это.") == "Сделай это.")
        #expect(clean("Короче говоря, сделай это.") == "Сделай это.")
    }

    @Test func removesCommaDelimitedFillers() {
        #expect(clean("Я, как бы, думаю, что это, типа, нормально.") == "Я думаю, что это нормально.")
        #expect(clean("Надо, это самое, переписать функцию.") == "Надо переписать функцию.")
        #expect(clean("Надо, в общем, переписать.") == "Надо переписать.")
        #expect(clean("Сделай так, вот.") == "Сделай так.")
        #expect(clean("Сделай так, короче.") == "Сделай так.")
    }

    @Test func fillersAfterSentenceBoundaryAreCapitalized() {
        #expect(clean("Я пошёл домой. Ну, потом вернулся.") == "Я пошёл домой. Потом вернулся.")
    }

    @Test func keepsMeaningfulUsesOfFillerWords() {
        #expect(clean("Как бы ты это сделал?") == "Как бы ты это сделал?")
        #expect(clean("Это как бы работает, но плохо.") == "Это как бы работает, но плохо.")
        #expect(clean("Укажи типа данных для переменной.") == "Укажи типа данных для переменной.")
        #expect(clean("Вот функция, которая падает.") == "Вот функция, которая падает.")
        #expect(clean("Ну и что?") == "Ну и что?")
        #expect(clean("Ну да, так и есть.") == "Ну да, так и есть.")
        #expect(clean("Сделай текст короче.") == "Сделай текст короче.")
        #expect(clean("Это значит, что тест упал.") == "Это значит, что тест упал.")
        #expect(clean("Это самое важное место в коде.") == "Это самое важное место в коде.")
        #expect(clean("В общем случае это неверно.") == "В общем случае это неверно.")
        #expect(clean("Он сказал, что типа устал.") == "Он сказал, что типа устал.")
    }

    @Test func keepsMeaningfulUsesOfEnglishFillerWords() {
        #expect(clean("I like this approach.") == "I like this approach.")
        #expect(clean("Do you know how it works?") == "Do you know how it works?")
        #expect(clean("It works like a charm.") == "It works like a charm.")
        #expect(clean("Well done, team.") == "Well done, team.")
    }

    @Test func removesEnglishFillersInClearPositions() {
        #expect(clean("I think, you know, we should refactor it.") == "I think we should refactor it.")
        #expect(clean("So we, like, need a new test.") == "So we need a new test.")
        #expect(clean("Well, I think it works.") == "I think it works.")
    }

    // MARK: Repetitions

    @Test func collapsesStutterRepetitions() {
        #expect(clean("я я я думаю, что всё хорошо") == "Я думаю, что всё хорошо.")
        #expect(clean("Надо надо сделать это") == "Надо сделать это.")
        #expect(clean("Я, я думаю так") == "Я думаю так.")
        #expect(clean("the the function is broken") == "The function is broken.")
        #expect(clean("Нет нет нет, не так.") == "Нет, не так.")
    }

    @Test func keepsLegitimateRepetitions() {
        #expect(clean("Да да, я понял.") == "Да да, я понял.")
        #expect(clean("Это очень очень важно.") == "Это очень очень важно.")
        #expect(clean("Он давно давно ушёл.") == "Он давно давно ушёл.")
        #expect(clean("Чуть-чуть подвинь.") == "Чуть-чуть подвинь.")
        #expect(clean("That is very very slow.") == "That is very very slow.")
    }

    // MARK: Self-corrections

    @Test func appliesSafeSelfCorrections() {
        #expect(clean("Встретимся в три, нет, в четыре.") == "Встретимся в четыре.")
        #expect(clean("Сделай кнопку красной, нет, синей.") == "Сделай кнопку синей.")
        #expect(clean("Вызови функцию, вернее, метод.") == "Вызови метод.")
        #expect(clean("Положи это в src, точнее, в lib.") == "Положи это в lib.")
        #expect(clean("Meet me at three, no wait, at four.") == "Meet me at four.")
        #expect(clean("Make it red, I mean, blue.") == "Make it blue.")
    }

    @Test func leavesAmbiguousCorrectionsAlone() {
        #expect(clean("Ты придёшь, нет, не приду.") == "Ты придёшь, нет, не приду.")
        #expect(clean("У меня нет времени.") == "У меня нет времени.")
        #expect(clean("Сделай три нет четыре.") == "Сделай три нет четыре.")
        #expect(clean("Точнее говоря, это баг.") == "Точнее говоря, это баг.")
        #expect(clean("Я устал, нет, серьёзно, это долго.") == "Я устал, нет, серьёзно, это долго.")
        #expect(clean("Я не знаю, нет, не так.") == "Я не знаю, нет, не так.")
    }

    /// «нет» as an answer, not a correction: «Пожалуй, нет, спасибо.» became «Спасибо.».
    @Test func keepsNetUsedAsAnAnswer() {
        for text in ["Пожалуй, нет, спасибо.", "Думаю, нет, спасибо.", "Наверное, нет, извини.",
                     "Я сказал ему, нет, никогда.", "Скорее, нет, наверное.", "Спасибо, нет, не надо.",
                     "Ты будешь чай? Пожалуй, нет, спасибо.", "Ответ был простой, нет, конечно.",
                     "Мне кажется, нет, увы."] {
            #expect(clean(text) == text, "\(text)")
        }
    }

    /// «X, нет, Y» with a lone Y still corrects when X and Y are the same kind of word.
    @Test func correctsLoneWordOfTheSameKind() {
        #expect(clean("Поставь три, нет, четыре.") == "Поставь четыре.")
        #expect(clean("Поставь 3, нет, 4.") == "Поставь 4.")
        #expect(clean("Сделай фон зелёным, нет, синим.") == "Сделай фон синим.")
        #expect(clean("Купи две, нет, три.") == "Купи три.")
    }

    @Test func appliesSameStartCorrectionAtSentenceStart() {
        // X and Y share the first word and have equal length — a clear restart.
        #expect(clean("Я думаю, нет, я уверен, что это баг в парсере.") == "Я уверен, что это баг в парсере.")
    }

    // MARK: Formatting

    @Test func normalizesWhitespaceAndPunctuationSpacing() {
        #expect(clean("  привет ,  мир .  ") == "Привет, мир.")
        #expect(clean("раз,два") == "Раз, два.")
        #expect(clean("число 1,5 и 3.14") == "Число 1,5 и 3.14.")
    }

    @Test func capitalizesFirstLetterAndAddsTerminalPunctuation() {
        #expect(clean("сделай рефакторинг") == "Сделай рефакторинг.")
        #expect(clean("сделай рефакторинг?") == "Сделай рефакторинг?")
        #expect(clean("hello world") == "Hello world.")
    }

    @Test func doesNotCapitalizeIdentifiersOrAddPeriodAfterCodeLikeTokens() {
        let dev = RuleCleaner(vocabulary: .defaultDeveloperGlossary)
        #expect(dev.cleanSync("git push origin main") == "git push origin main.")
        #expect(dev.cleanSync("useEffect не вызывается") == "useEffect не вызывается.")
        #expect(dev.cleanSync("открой src/main.swift") == "Открой src/main.swift")
        #expect(dev.cleanSync("Ну, useEffect не вызывается.") == "useEffect не вызывается.")
    }

    @Test func singleWordAndEmptyInputs() {
        #expect(clean("ок") == "Ок")
        #expect(clean("") == "")
        #expect(clean("   ") == "")
        #expect(clean("эээ") == "")
        #expect(clean("Ну, эээ.") == "")
    }

    // MARK: Vocabulary

    @Test func appliesVocabularyBeforeOtherRules() {
        let vocab = Vocabulary(entries: [VocabularyEntry(canonical: "Kubernetes", aliases: ["кубернетис"])])
        let c = RuleCleaner(vocabulary: vocab)
        #expect(c.cleanSync("ну, задеплой это в кубернетис") == "Задеплой это в Kubernetes.")
    }

    @Test func conformsToTextCleaner() async throws {
        let result = try await cleaner.clean("ну, привет всем", context: DictationContext())
        #expect(result == "Привет всем.")
    }
}
