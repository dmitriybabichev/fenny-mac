import Testing
@testable import FennyCore

@Suite struct PhraseLoopCollapserTests {
    private func collapse(_ s: String) -> String { PhraseLoopCollapser.collapse(s).text }

    @Test func cutsAWhisperLoopToOneOccurrence() {
        let looped = "Проверь список: React, Redis, " + String(repeating: "Kafka, Vue, ", count: 30) + "Kafka"
        let result = PhraseLoopCollapser.collapse(looped)
        #expect(result.collapsed)
        #expect(result.text == "Проверь список: React, Redis, Kafka, Vue.")
    }

    @Test func cutsARepeatedWordAndARepeatedPhrase() {
        #expect(collapse("Спасибо. Спасибо. Спасибо. Спасибо. Спасибо. Спасибо.") == "Спасибо.")
        #expect(collapse("Сделай это. Проверь тест, проверь тест, проверь тест, проверь тест, и закоммить.")
                == "Сделай это. Проверь тест, и закоммить.")
    }

    @Test func leavesLiveSpeechAlone() {
        for text in [
            "Раз, два, три, четыре, пять, шесть, семь, восемь.",
            "да, да, да, конечно.",
            "Нет, нет, нет, нет, это не так.", // a word four times stays: the bar is five
            "The quick brown fox jumps over the lazy dog.",
            "Короткий текст",
            "",
        ] {
            let result = PhraseLoopCollapser.collapse(text)
            #expect(!result.collapsed, "\(text)")
            #expect(result.text == text)
        }
    }

    @Test func cutsALoopInsideOneWord() {
        // A loop with no spaces is one "word" to the word rules (224 tokens of «.T.JS»).
        let looped = "Jira, Microsoft.js, NestJS.js, NestJS" + String(repeating: ".T.JS", count: 40) + ".T.J"
        let result = PhraseLoopCollapser.collapse(looped)
        #expect(result.collapsed)
        #expect(result.text == "Jira, Microsoft.js, NestJS.js, NestJS.T.")
        // Broken once mid-way, then looping again: both runs go.
        let twice = "NestJS" + String(repeating: ".T.JS", count: 20) + "Z" + String(repeating: ".T.JS", count: 20)
        #expect(collapse(twice) == "NestJS.T.Z.T.JS.")
    }

    @Test func leavesRepeatsInsideWordsThatArentLoopsAlone() {
        for text in [
            "Адрес 192.168.1.1, хост www.example.com.",
            "Хахахаха, смешно.",
            "ababab abc",
            "Разделитель ------ и ещё ====.",
            "Версия 1.1.1.1.1 вышла.",
            // A long laugh or a long number written out is still the user's: the bar is 40 characters.
            "Ахахахахахахахахахахахахахахахахаха, ну ты даёшь.",
            "Сумма 100000000000000000000000000000000000 рублей.",
        ] {
            let result = PhraseLoopCollapser.collapse(text)
            #expect(!result.collapsed, "\(text)")
            #expect(result.text == text)
        }
    }

    @Test func survivesShortTailsNearTheEnd() {
        // The phrase-length range is empty near the end: must not trap.
        #expect(collapse("а б в г д") == "а б в г д")
        #expect(collapse("x x x x x") == "x.")
    }
}
