import Foundation
import Testing
@testable import FennyCore

/// Runs baseline + one observation, returns the observation.
private func observe(inserted: String, baseline: String, current: String) -> CorrectionObservation {
    guard var detector = CorrectionDetector(insertedText: inserted) else { return .vanished }
    guard detector.captureBaseline(from: baseline) else { return .vanished }
    return detector.observe(current)
}

private func candidate(_ obs: CorrectionObservation) -> CorrectionCandidate? {
    if case .candidate(let c) = obs { return c }
    return nil
}

@Suite struct CorrectionTokenizerTests {
    @Test func splitsOnPunctuationBoxDrawingAndNewlines() {
        let words = CorrectionDetector.tokenize("│ > привет,\nмир! │ re-use it's v1.2 ─── foo_bar").map(\.text)
        #expect(words == ["привет", "мир", "re-use", "it's", "v1.2", "foo_bar"])
    }

    @Test func innerJoinersOnlyBetweenWordChars() {
        let words = CorrectionDetector.tokenize("end. -start 'quoted' a--b").map(\.text)
        #expect(words == ["end", "start", "quoted", "a", "b"])
    }
}

@Suite struct CorrectionDetectorTests {
    @Test func fannyToFennyInsideSentence() {
        let t = "у меня есть приложение Fanny"
        let obs = observe(inserted: t,
                          baseline: "Привет! у меня есть приложение Fanny и оно классное",
                          current: "Привет! у меня есть приложение Fenny и оно классное")
        #expect(candidate(obs) == CorrectionCandidate(old: "Fanny", new: "Fenny"))
    }

    @Test func telegramFieldContainingOnlyT() {
        let t = "у меня есть приложение Fanny."
        let obs = observe(inserted: t, baseline: t, current: "у меня есть приложение Fenny.")
        #expect(candidate(obs) == CorrectionCandidate(old: "Fanny", new: "Fenny"))
    }

    @Test func terminalWrappedTextWithBoxesPromptAndStatusLine() {
        let t = "проверь как работает приложение Fanny на новой сборке"
        let baseline = """
        ╭──────────────────────────────╮
        │ > проверь как работает       │
        │ приложение Fanny на новой    │
        │ сборке                       │
        ╰──────────────────────────────╯
          ✻ Thinking… 3s · 120 tokens
        """
        let current = """
        ╭──────────────────────────────╮
        │ > проверь как работает       │
        │ приложение Fenny на новой    │
        │ сборке                       │
        ╰──────────────────────────────╯
          ✻ Brewing… 9s · 480 tokens · esc to interrupt
        """
        #expect(candidate(observe(inserted: t, baseline: baseline, current: current))
                == CorrectionCandidate(old: "Fanny", new: "Fenny"))
    }

    @Test func cyrillicNameFix() {
        let t = "передай Кира что встреча завтра"
        let obs = observe(inserted: t, baseline: t, current: "передай Киря что встреча завтра")
        #expect(candidate(obs) == CorrectionCandidate(old: "Кира", new: "Киря"))
    }

    @Test func twoOldWordsToOneNew() {
        let t = "спроси у чат жпт про это"
        let obs = observe(inserted: t, baseline: t, current: "спроси у ChatGPT про это")
        #expect(candidate(obs) == CorrectionCandidate(old: "чат жпт", new: "ChatGPT"))
    }

    @Test func grammarFixIsAStructuralCandidateThatTheSpellingGateRejects() {
        let t = "я сделал это завтра утром"
        let obs = observe(inserted: t, baseline: t, current: "я сделаю это завтра утром")
        #expect(candidate(obs) == CorrectionCandidate(old: "сделал", new: "сделаю"))
        #expect(!CorrectionDetector.passesSpellingGate(old: "сделал", new: "сделаю", isKnownWord: fakeDictionary.isKnown))
    }

    /// «Фуччи макачи», «макачи» fixed to «маккккачи», Enter.
    @Test func unknownWordFixIsACandidate() {
        let t = "Фуччи макачи"
        let obs = observe(inserted: t, baseline: t, current: "Фуччи маккккачи")
        #expect(candidate(obs) == CorrectionCandidate(old: "макачи", new: "маккккачи"))
        #expect(CorrectionDetector.passesSpellingGate(old: "макачи", new: "маккккачи", isKnownWord: fakeDictionary.isKnown))
    }

    @Test func threeSeparateChangesRejected() {
        let t = "один два три четыре пять шесть семь восемь девять десять"
        let obs = observe(inserted: t, baseline: t,
                          current: "один Двва три четыре Пятть шесть семь Восемм девять десять")
        #expect(candidate(obs) == nil)
    }

    @Test func twoSeparateChangesRejected() {
        let t = "один два три четыре пять шесть семь восемь девять десять"
        let obs = observe(inserted: t, baseline: t,
                          current: "один Двва три четыре пять шесть семь Восемм девять десять")
        #expect(obs == .noCandidate)
    }

    @Test func wholeTextRewrittenRejected() {
        let t = "у меня есть приложение Fanny"
        let obs = observe(inserted: t, baseline: t, current: "совсем другой текст про погоду")
        #expect(obs == .vanished)
    }

    @Test func singleWordLocatedByNeighbourNotUnrelatedWord() {
        let t = "Fanny"
        let baseline = "Скажи Fanny привет, а Fany пусть ждёт"
        let current = "Скажи Fenny привет, а Fany пусть ждёт"
        #expect(candidate(observe(inserted: t, baseline: baseline, current: current))
                == CorrectionCandidate(old: "Fanny", new: "Fenny"))
    }

    @Test func singleWordWithoutMatchingNeighbourIsNotMatchedElsewhere() {
        let t = "Fanny"
        // Baseline neighbours: "Скажи" / "привет". After the edit both neighbours changed and the
        // only similar word sits elsewhere — no match.
        let obs = observe(inserted: t, baseline: "Скажи Fanny привет", current: "Пока Fenny всем, Fany")
        #expect(candidate(obs) == nil)
    }

    @Test func punctuationOnlyChangeRejected() {
        let t = "у меня есть приложение Fanny"
        let obs = observe(inserted: t, baseline: t, current: "У меня, есть приложение — Fanny!")
        #expect(candidate(obs) == nil)
    }

    @Test func unchangedTextIsUnchanged() {
        let t = "у меня есть приложение Fanny"
        #expect(observe(inserted: t, baseline: t, current: t + " и ещё") == .unchanged)
    }

    @Test func caseOnlyCapitalizationRejected() {
        // Capitalizing a word says nothing about it being misheard (a new sentence, emphasis…).
        let t = "я пользуюсь fenny каждый день"
        #expect(observe(inserted: t, baseline: t, current: "я пользуюсь Fenny каждый день") == .noCandidate)
        let u = "привет как дела"
        #expect(observe(inserted: u, baseline: u, current: "привет. Как дела") == .noCandidate)
    }

    @Test func caseOnlyWithInnerUppercaseAccepted() {
        let t = "купил новый iphone вчера"
        #expect(candidate(observe(inserted: t, baseline: t, current: "купил новый iPhone вчера"))
                == CorrectionCandidate(old: "iphone", new: "iPhone"))
    }

    @Test func caseOnlyRejectedForFirstWord() {
        let t = "привет как дела у тебя"
        let obs = observe(inserted: t, baseline: t, current: "Привет как дела у тебя")
        #expect(obs == .noCandidate)
    }

    @Test func baselineNotFound() {
        guard var d = CorrectionDetector(insertedText: "у меня есть приложение Fanny") else {
            Issue.record("nil detector"); return
        }
        #expect(d.captureBaseline(from: "что-то совсем другое") == false)
        #expect(CorrectionDetector(insertedText: "  ...  ") == nil)
    }

    @Test func newPhraseStripsSurroundingPunctuation() {
        let t = "открой файл в вскод сейчас"
        let obs = observe(inserted: t, baseline: t, current: "открой файл в «VSCode» сейчас")
        #expect(candidate(obs) == CorrectionCandidate(old: "вскод", new: "VSCode"))
    }
}

/// A stand-in for the system spell checker: these words are real words, everything else is not.
struct FakeDictionary: Sendable {
    let words: Set<String> = [
        "their", "there", "is", "it", "dont", "don't", "сделал", "сделаю", "москва", "москве", "москвой",
        "иван", "ивану", "андрей", "андрею", "как", "кира", "киры", "fanny", "react", "привет", "дела",
    ]
    func isKnown(_ word: String) -> Bool { words.contains(word.lowercased()) }
}

let fakeDictionary = FakeDictionary()

@Suite struct VocabularyFixRuleTests {
    private func fix(_ old: String, _ new: String) -> Bool {
        CorrectionDetector.isVocabularyFix(old: old, new: new, isKnownWord: fakeDictionary.isKnown)
    }

    @Test func structuralRules() {
        let fix = CorrectionDetector.isVocabularyFix(old:new:)
        #expect(fix("Fanny", "Fenny"))
        #expect(fix("чат жпт", "ChatGPT"))
        #expect(fix("сделал", "сделаю"))  // structurally fine; the spelling gate decides
        #expect(!fix("Fanny", "Fanny"))
        #expect(!fix("ежик", "ёжик"))
        #expect(!fix("Fenny", "fenny"))
        #expect(!fix("Fanny", "Zorglubbix"))
        #expect(!fix("a", "B"))
        #expect(!fix("12", "13"))
    }

    /// Same script: real words only (grammar, typos) are never offered, in any language.
    @Test func realWordsAreNotOffered() {
        #expect(!fix("their", "there"))
        #expect(!fix("is", "it"))
        #expect(!fix("dont", "don't"))
        #expect(!fix("сделал", "сделаю"))
        #expect(!fix("Сделал", "Сделаю"))
        #expect(!fix("Their", "There"))
        #expect(!fix("Москва", "Москве"))
        #expect(!fix("Иван", "Ивану"))
        #expect(!fix("Андрей", "Андрею"))
        #expect(!fix("Москва", "Москвой"))
        #expect(!fix("Кира", "Киры"))
        #expect(!fix("сделал", "Сделаю"))
    }

    /// A new word the dictionary doesn't know is a name/term; another alphabet is never grammar.
    @Test func namesAndTermsAreOffered() {
        #expect(fix("Кира", "Киря"))
        #expect(fix("Fanny", "Fenny"))
        #expect(fix("fanny", "Fenny"))
        #expect(fix("макачи", "маккккачи"))
        #expect(fix("кубик", "кубер"))
        #expect(fix("реакт", "React"))
        #expect(fix("чат жпт", "ChatGPT"))
        #expect(fix("юзэффект", "useEffect"))
        #expect(fix("gpt", "GPT4"))
        #expect(fix("юз эффект", "useEffect"))
    }

    @Test func spellingGateScope() {
        // Another alphabet or a case-only edit never asks the dictionary.
        #expect(!CorrectionDetector.needsSpellingGate(old: "реакт", new: "React"))
        #expect(!CorrectionDetector.needsSpellingGate(old: "iphone", new: "iPhone"))
        #expect(CorrectionDetector.needsSpellingGate(old: "Fanny", new: "Fenny"))
        // Digits / inner uppercase count as unknown even if the dictionary says otherwise.
        let everything: (String) -> Bool = { _ in true }
        #expect(CorrectionDetector.passesSpellingGate(old: "use effect", new: "useEffect", isKnownWord: everything))
        #expect(CorrectionDetector.passesSpellingGate(old: "gpt", new: "gpt4", isKnownWord: everything))
        #expect(CorrectionDetector.passesSpellingGate(old: "Fanny", new: "Fenny", isKnownWord: everything)) // capitalized name mid-sentence: name path
        // One unknown word in a multi-word phrase is enough.
        #expect(CorrectionDetector.passesSpellingGate(old: "как и", new: "как Киря", isKnownWord: fakeDictionary.isKnown))
    }

    /// Case-only edits teach nothing unless the new form is a term (inner uppercase).
    @Test func caseOnlyEdits() {
        #expect(!fix("как", "Как"))
        #expect(!fix("кира", "Кира"))
        #expect(!fix("fenny", "Fenny"))
        #expect(!fix("москва", "Москва"))
        #expect(!fix("Vscode", "VSCode"))
        #expect(fix("iphone", "iPhone"))
        #expect(fix("vscode", "VSCode"))
    }
}

@Suite struct CorrectionCommitTrackerTests {
    let fenny = CorrectionCandidate(old: "Fanny", new: "Fenny")
    let fenn = CorrectionCandidate(old: "Fanny", new: "Fenn")
    let fnny = CorrectionCandidate(old: "Fanny", new: "Fnny")

    /// Times below are read START times (`readStartedAt`) and key-down times.
    func tracker() -> CorrectionCommitTracker { CorrectionCommitTracker(settle: 0.3, confirmDelay: 0.1, keyEcho: 0.05) }

    @Test func pauseMidEditNeverCommits() {
        var tracker = tracker()
        #expect(tracker.observe(.unchanged, readStartedAt: 0) == .keepWatching)
        // The user starts fixing the word, stops to think for seconds: nothing happens.
        tracker.keyDown(at: 0.1)
        #expect(tracker.observe(.candidate(fnny), readStartedAt: 0.2) == .keepWatching)
        for t in stride(from: 0.4, through: 5.0, by: 0.2) {
            #expect(tracker.observe(.candidate(fnny), readStartedAt: t) == .keepWatching)
        }
        tracker.keyDown(at: 5.1)
        #expect(tracker.observe(.candidate(fenny), readStartedAt: 5.2) == .keepWatching)
        #expect(tracker.observe(.candidate(fenny), readStartedAt: 9.0) == .keepWatching)
    }

    @Test func enterAfterFixCommits() {
        var tracker = tracker()
        tracker.keyDown(at: 0.15)
        #expect(tracker.observe(.candidate(fenny), readStartedAt: 0.2) == .keepWatching)
        #expect(tracker.returnPressed(at: 0.55) == .commit(fenny))
        // Once per dictation.
        #expect(tracker.observe(.candidate(fenny), readStartedAt: 0.6) == .stop)
        #expect(tracker.returnPressed(at: 0.7) == .stop)
    }

    /// «Fenn», a pause, then «y» + Return within 150 ms: the «Fenn» read predates the last key — never learned.
    @Test func halfTypedWordIsNotCommittedOnReturn() {
        var tracker = tracker()
        tracker.keyDown(at: 0.0)
        #expect(tracker.observe(.candidate(fenn), readStartedAt: 0.1) == .keepWatching)
        #expect(tracker.observe(.candidate(fenn), readStartedAt: 0.3) == .keepWatching)
        tracker.keyDown(at: 0.45)  // «y»
        #expect(tracker.returnPressed(at: 0.5) == .readAgain(at: 0.6))
        // Telegram: sent, the field is empty.
        #expect(tracker.observe(.vanished, readStartedAt: 0.6) == .stop)
    }

    @Test func returnUsesTheReadStartedAfterReturn() {
        var tracker = tracker()
        tracker.keyDown(at: 0.0)
        #expect(tracker.observe(.candidate(fenn), readStartedAt: 0.1) == .keepWatching)
        tracker.keyDown(at: 0.45)
        #expect(tracker.returnPressed(at: 0.5) == .readAgain(at: 0.6))
        // A read already in flight when Return came (started before it) does not decide.
        #expect(tracker.observe(.candidate(fenn), readStartedAt: 0.48) == .readAgain(at: 0.6))
        // An editor: Return was a newline, the word stays — the read after Return wins.
        #expect(tracker.observe(.candidate(fenny), readStartedAt: 0.6) == .commit(fenny))
    }

    @Test func keyEchoMarginGuardsAReadRacingTheKey() {
        var tracker = tracker()
        tracker.keyDown(at: 0.3)
        // Started 20 ms after the key: the app may not have applied it yet.
        #expect(tracker.observe(.candidate(fenn), readStartedAt: 0.32) == .keepWatching)
        #expect(tracker.returnPressed(at: 0.4) == .readAgain(at: 0.5))
    }

    @Test func enterWithoutFixKeepsWatching() {
        var tracker = tracker()
        #expect(tracker.observe(.unchanged, readStartedAt: 0) == .keepWatching)
        #expect(tracker.returnPressed(at: 0.5) == .readAgain(at: 0.6))
        #expect(tracker.observe(.unchanged, readStartedAt: 0.6) == .keepWatching)
        tracker.keyDown(at: 0.9)
        #expect(tracker.observe(.candidate(fenny), readStartedAt: 1.0) == .keepWatching)
        #expect(tracker.returnPressed(at: 1.5) == .commit(fenny))
    }

    @Test func typingAfterReturnBeforeTheConfirmingReadKeepsWatching() {
        var tracker = tracker()
        tracker.keyDown(at: 0.45)
        #expect(tracker.returnPressed(at: 0.5) == .readAgain(at: 0.6))
        tracker.keyDown(at: 0.62)
        #expect(tracker.observe(.candidate(fenn), readStartedAt: 0.6) == .keepWatching)
    }

    @Test func vanishAfterStableCandidateCommits() {
        var tracker = tracker()
        tracker.keyDown(at: -0.1)
        #expect(tracker.observe(.candidate(fenny), readStartedAt: 0) == .keepWatching)
        #expect(tracker.observe(.candidate(fenny), readStartedAt: 0.2) == .keepWatching)
        #expect(tracker.observe(.candidate(fenny), readStartedAt: 0.4) == .keepWatching)
        #expect(tracker.observe(.vanished, readStartedAt: 0.6) == .commit(fenny))
    }

    @Test func vanishAfterTypingSinceTheCandidateGivesNothing() {
        var tracker = tracker()
        #expect(tracker.observe(.candidate(fenn), readStartedAt: 0) == .keepWatching)
        #expect(tracker.observe(.candidate(fenn), readStartedAt: 0.4) == .keepWatching)
        tracker.keyDown(at: 0.5)  // «y», then the Send button
        #expect(tracker.observe(.vanished, readStartedAt: 0.6) == .stop)
    }

    @Test func vanishAfterFreshCandidateGivesNothing() {
        var tracker = tracker()
        #expect(tracker.observe(.candidate(fnny), readStartedAt: 0) == .keepWatching)
        #expect(tracker.observe(.vanished, readStartedAt: 0.2) == .stop)
    }

    @Test func candidateRevertedForgetsIt() {
        var tracker = tracker()
        #expect(tracker.observe(.candidate(fenny), readStartedAt: 0) == .keepWatching)
        #expect(tracker.observe(.candidate(fenny), readStartedAt: 0.4) == .keepWatching)
        #expect(tracker.observe(.unchanged, readStartedAt: 0.6) == .keepWatching)
        #expect(tracker.observe(.vanished, readStartedAt: 0.8) == .stop)
    }
}

@Suite struct VocabularyLearningTests {
    @Test func appendsAliasToExistingCanonical() {
        let id = UUID()
        let v = Vocabulary(entries: [VocabularyEntry(id: id, canonical: "Fenny", aliases: ["фенни"])])
        let learned = v.learning(alias: "Fanny", canonical: "fenny")
        #expect(learned.entries == [VocabularyEntry(id: id, canonical: "Fenny", aliases: ["фенни", "Fanny"])])
        // Already present (case-insensitive): unchanged.
        #expect(learned.learning(alias: "fanny", canonical: "Fenny") == learned)
    }

    @Test func createsNewEntry() {
        let v = Vocabulary(entries: [VocabularyEntry(canonical: "React", aliases: ["реакт"])])
        let learned = v.learning(alias: "Fanny", canonical: "Fenny")
        #expect(learned.entries.count == 2)
        #expect(learned.entries[1].canonical == "Fenny")
        #expect(learned.entries[1].aliases == ["Fanny"])
    }

    @Test func knownPair() {
        let v = Vocabulary(entries: [VocabularyEntry(canonical: "Кирё", aliases: ["кира"])])
        #expect(v.knowsCorrection(old: "Кира", new: "кирё"))
        #expect(v.knowsCorrection(old: "КИРА", new: "Кире"))
        #expect(!v.knowsCorrection(old: "Кира", new: "Киря"))
        #expect(!v.knowsCorrection(old: "Кирилл", new: "Кирё"))
    }

    @MainActor @Test func storeLearn() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = VocabularyStore(directory: dir, builtIn: .empty)
        store.learn(alias: "Fanny", canonical: "Fenny")
        store.learn(alias: "Фенни", canonical: "fenny")
        #expect(store.userVocabulary.entries.count == 1)
        #expect(store.userVocabulary.entries[0].aliases == ["Fanny", "Фенни"])
        #expect(store.effectiveVocabulary.apply(to: "это Fanny") == "это Fenny")
    }

    @Test func unlearnTakesBackExactlyWhatWasAdded() {
        let id = UUID()
        let original = Vocabulary(entries: [VocabularyEntry(id: id, canonical: "Fenny", aliases: ["фенни"])])
        var v = original
        let change = v.learn(alias: "Fanny", canonical: "fenny")
        #expect(change == .addedAlias(entryID: id, alias: "Fanny"))
        #expect(v.learn(alias: "fanny", canonical: "Fenny") == nil)
        v.unlearn(change!)
        #expect(v == original)

        var w = original
        let created = w.learn(alias: "Кира", canonical: "Кирё")
        guard case .createdEntry(let newID)? = created else { Issue.record("expected a new entry"); return }
        #expect(w.entries.last?.id == newID)
        w.unlearn(created!)
        #expect(w == original)
    }
}

/// Names the system dictionary happens to know («fenny» is an English adjective).
@Suite struct SpellingGateNamePathTests {
    let known: Set<String> = ["fenny", "fanny", "москва", "москве", "иван", "ивану", "когда", "тогда", "сделаю", "как"]
    func gate(_ old: String, _ new: String, start: Bool = false) -> Bool {
        CorrectionDetector.passesSpellingGate(old: old, new: new, atSentenceStart: start) { known.contains($0.lowercased()) }
    }

    @Test func knownCapitalizedNameMidSentencePasses() {
        #expect(gate("Fanny", "Fenny"))
    }

    @Test func caseFormsAndSentenceStartsStayRejected() {
        #expect(!gate("Москва", "Москве"))
        #expect(!gate("Иван", "Ивану"))
        #expect(!gate("Когда", "Тогда", start: true))
        #expect(!gate("Fanny", "Fenny", start: true)) // known word at a sentence start: no signal
        #expect(!gate("сделал", "сделаю"))
    }

    @Test func detectorMarksSentenceStart() {
        var d = CorrectionDetector(insertedText: "Готово. Fanny работает")!
        _ = d.captureBaseline(from: "Готово. Fanny работает")
        if case .candidate(let c) = d.observe("Готово. Fenny работает") {
            #expect(c.atSentenceStart)
        } else {
            Issue.record("expected a candidate")
        }
        var m = CorrectionDetector(insertedText: "у меня есть Fanny тут")!
        _ = m.captureBaseline(from: "у меня есть Fanny тут")
        if case .candidate(let c) = m.observe("у меня есть Fenny тут") {
            #expect(!c.atSentenceStart)
        } else {
            Issue.record("expected a candidate")
        }
    }
}
