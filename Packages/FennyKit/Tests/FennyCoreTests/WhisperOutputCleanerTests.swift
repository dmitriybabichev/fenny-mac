import Testing
@testable import FennyCore

/// Rule cleanup against strings Whisper (large-v3-turbo) actually produces for RU/EN dictation.
@Suite struct WhisperOutputCleanerTests {
    let cleaner = RuleCleaner()
    private func clean(_ s: String) -> String { cleaner.cleanSync(s) }

    // MARK: Hesitation spellings

    @Test func removesLeadingHesitationsInWhisperSpellings() {
        #expect(clean("Ээээ, ну короче, надо в 3, нет в 4 часа.") == "Надо в 4 часа.")
        #expect(clean("Э-ээ, сделай рефакторинг useEffect.") == "Сделай рефакторинг useEffect.")
        #expect(clean("Ммм, давай так.") == "Давай так.")
        #expect(clean("Эм, давай так.") == "Давай так.")
        #expect(clean("Э-э-э, давай так.") == "Давай так.")
        #expect(clean("Ээ-э, давай так.") == "Давай так.")
        #expect(clean("Мм, давай так.") == "Давай так.")
        #expect(clean("М, давай так, я, я думаю, что это, как бы, нормально.") == "Давай так, я думаю, что это нормально.")
        #expect(clean("Длина 5 м, не больше.") == "Длина 5 м, не больше.")
        #expect(clean("Хм, не знаю.") == "Не знаю.")
        #expect(clean("Хмм, не знаю.") == "Не знаю.")
        #expect(clean("А-а-а, понял.") == "Понял.")
        #expect(clean("Ааа, понял.") == "Понял.")
        // "вот это" without a following comma is ambiguous ("this one here") and stays.
        #expect(clean("Эммм, ну, вот это надо убрать.") == "Вот это надо убрать.")
    }

    @Test func removesMidSentenceHesitationsWithSurroundingCommas() {
        #expect(clean("Я думаю, мм, что да.") == "Я думаю что да.")
        #expect(clean("Сделай, э-э, рефакторинг.") == "Сделай рефакторинг.")
        #expect(clean("Сделай, эээ, рефакторинг, ммм, вот этого компонента.") == "Сделай рефакторинг вот этого компонента.")
        #expect(clean("Положи это в src, хм, нет, в lib.") == "Положи это в lib.")
    }

    @Test func removesEnglishHesitationsOfAnyLengthAndCase() {
        #expect(clean("Umm, uhh, let's go.") == "Let's go.")
        #expect(clean("UM, let's go.") == "Let's go.")
        #expect(clean("Erm, I think, uhm, this works.") == "I think this works.")
        #expect(clean("Hmm, okay.") == "Okay.")
        #expect(clean("So, um-m, we need, uh-uh, a test.") == "So we need a test.")
    }

    @Test func hesitationLettersInsideWordsAndUnitsSurvive() {
        #expect(clean("I'm here and I'm fine.") == "I'm here and I'm fine.")
        #expect(clean("Размер 5 мм, не больше.") == "Размер 5 мм, не больше.")
        #expect(clean("Отступ 10мм слева.") == "Отступ 10мм слева.")
        #expect(clean("The gap is 5 mm wide.") == "The gap is 5 mm wide.")
        #expect(clean("А понял, спасибо.") == "А понял, спасибо.")
        #expect(clean("А, понял.") == "А, понял.")
        #expect(clean("Хмель и солод.") == "Хмель и солод.")
        #expect(clean("Эмма умеет.") == "Эмма умеет.")
    }

    // MARK: Filler chains

    @Test func removesChainsOfFillersAtSentenceStart() {
        #expect(clean("Ну короче, надо переписать.") == "Надо переписать.")
        #expect(clean("Ну, короче, надо переписать.") == "Надо переписать.")
        #expect(clean("Эээ ну типа, надо переписать.") == "Надо переписать.")
        #expect(clean("Ну вот как бы, надо переписать.") == "Надо переписать.")
    }

    @Test func fillerChainWithoutCommaIsLeftAlone() {
        // Without the comma we can't tell a filler from the start of a real sentence.
        #expect(clean("Ну короче надо переписать.") == "Ну короче надо переписать.")
        #expect(clean("Короче вот это надо убрать.") == "Короче вот это надо убрать.")
    }

    // MARK: Leftover punctuation after removals

    @Test func removalLeavesNoDanglingPunctuation() {
        #expect(clean(", эээ, привет") == "Привет")
        #expect(clean("Эээ, , привет всем.") == "Привет всем.")
        #expect(clean("Привет, эээ, , всем.") == "Привет всем.")
        #expect(clean("Эээ. Привет всем.") == "Привет всем.")
    }

    // MARK: Temperature-fallback output: all lowercase, no punctuation

    @Test func formatsLowercaseUnpunctuatedOutput() {
        #expect(clean("сделай рефакторинг useEffect и закоммить в main") == "Сделай рефакторинг useEffect и закоммить в main.")
        #expect(clean("ээ сделай рефакторинг useEffect и закоммить в main") == "Сделай рефакторинг useEffect и закоммить в main.")
        #expect(clean("ну сделай рефакторинг") == "Ну сделай рефакторинг.") // "ну" without comma stays (ambiguous)
        #expect(clean("добавь миграцию для таблицы users") == "Добавь миграцию для таблицы users.")
        #expect(clean("open the file and fix the bug") == "Open the file and fix the bug.")
    }

    // MARK: Self-corrections the way Whisper writes them

    @Test func correctionWhenSentenceContinuesAfterReplacement() {
        // Whisper's rendering of the canonical example: Y ("в 4") is followed by more words.
        #expect(clean("Эээ, ну короче, надо встретиться в 3, нет, в 4 часа.") == "Надо встретиться в 4 часа.")
        #expect(clean("Сделай кнопку красной, нет, синей и большой.") == "Сделай кнопку красной, нет, синей и большой.") // no shared word: left alone
    }

    @Test func commalessCorrectionNeedsSharedFirstWord() {
        #expect(clean("Встретимся в 3, нет в 4.") == "Встретимся в 4.")
        #expect(clean("Встретимся в три, нет в четыре часа.") == "Встретимся в четыре часа.")
        // Negation, not a correction.
        #expect(clean("Я пойду домой, нет на работу.") == "Я пойду домой, нет на работу.")
        #expect(clean("Это не так, нет не так.") == "Это не так, нет не так.")
        #expect(clean("Он сказал, нет у него денег.") == "Он сказал, нет у него денег.")
    }
}

/// Hesitations in the languages added with «Мои языки» — and the real words that must survive.
@Suite struct MultilingualFillerTests {
    let cleaner = RuleCleaner()
    private func clean(_ s: String) -> String { cleaner.cleanSync(s) }

    @Test func removesHesitations() {
        #expect(clean("Äh, wir treffen uns morgen.") == "Wir treffen uns morgen.")
        #expect(clean("Wir treffen uns, ähm, morgen.") == "Wir treffen uns morgen.")
        #expect(clean("Euh, on se voit demain.") == "On se voit demain.")
        #expect(clean("On se voit, euh, demain.") == "On se voit demain.")
        #expect(clean("Eeh, nos vemos mañana.") == "Nos vemos mañana.")
        #expect(clean("Humm, vamos amanhã.") == "Vamos amanhã.")
    }

    @Test func keepsRealWords() {
        #expect(clean("Este proyecto es bueno.") == "Este proyecto es bueno.")
        #expect(clean("O projeto é bom.") == "O projeto é bom.")
        #expect(clean("¿Vienes mañana, eh?") == "¿Vienes mañana, eh?")
        #expect(clean("Heute ist es schön.") == "Heute ist es schön.")
        #expect(clean("Il a eu un problème.") == "Il a eu un problème.")
        #expect(clean("The bees hum in the garden.") == "The bees hum in the garden.")
        #expect(clean("The bolt is 10 mm long.") == "The bolt is 10 mm long.")
        #expect(clean("Hehe, nice.") == "Hehe, nice.")
        // "o sea" is a connector ("that is"), not a filler.
        #expect(clean("Llegamos el lunes, o sea, mañana.") == "Llegamos el lunes, o sea, mañana.")
        #expect(cleaner.cleanSync("Das Heu ist trocken.", languages: ["de", "fr"]) == "Das Heu ist trocken.")
        #expect(cleaner.cleanSync("Heu, on y va.", languages: ["fr", "en"]) == "On y va.")
    }

    /// "um" is a hesitation in English but a word in German and Portuguese ("morgen um 10"
    /// must keep its "um").
    @Test func keepsUmWhenGermanOrPortugueseIsInPlay() {
        #expect(cleaner.cleanSync("Morgen um 10 prüfen wir den Bericht.", languages: ["en", "de"])
                == "Morgen um 10 prüfen wir den Bericht.")
        #expect(cleaner.cleanSync("Mande um relatório amanhã.", languages: ["pt"]) == "Mande um relatório amanhã.")
        #expect(cleaner.cleanSync("Um, let's ship it.", languages: ["en", "de"]) == "Um, let's ship it.")
        // English (and Russian) only: still a hesitation; elongated forms go whatever the languages.
        #expect(cleaner.cleanSync("Um, let's ship it.", languages: ["en", "es"]) == "Let's ship it.")
        #expect(cleaner.cleanSync("Umm, let's ship it.", languages: ["en", "de"]) == "Let's ship it.")
    }
}
