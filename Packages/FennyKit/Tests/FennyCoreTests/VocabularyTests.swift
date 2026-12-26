import Foundation
import Testing
@testable import FennyCore

@Suite struct VocabularyTests {
    let vocab = Vocabulary(entries: [
        VocabularyEntry(canonical: "Kubernetes", aliases: ["кубернетис", "кубер нетис"]),
        VocabularyEntry(canonical: "useEffect", aliases: ["юз эффект", "юзэффект"]),
        VocabularyEntry(canonical: "git push", aliases: ["гит пуш"]),
        VocabularyEntry(canonical: "git", aliases: ["гит"]),
        VocabularyEntry(canonical: "React", aliases: ["реакт"]),
    ])

    @Test func termsAreCanonicalForms() {
        #expect(vocab.terms == ["Kubernetes", "useEffect", "git push", "git", "React"])
    }

    @Test func replacesWholeWordAliasCaseInsensitively() {
        #expect(vocab.apply(to: "Разверни это в Кубернетис") == "Разверни это в Kubernetes")
        #expect(vocab.apply(to: "разверни в КУБЕРНЕТИС.") == "разверни в Kubernetes.")
    }

    @Test func replacesMultiWordAliasWithFlexibleWhitespace() {
        #expect(vocab.apply(to: "используй юз  эффект здесь") == "используй useEffect здесь")
        #expect(vocab.apply(to: "кубер нетис") == "Kubernetes")
    }

    @Test func longestAliasWinsOverPrefix() {
        // "гит пуш" must map to "git push", not "git пуш".
        #expect(vocab.apply(to: "сделай гит пуш и гит статус") == "сделай git push и git статус")
    }

    @Test func doesNotTouchCyrillicWordsContainingAlias() {
        // "реактор" and "реактивный" contain "реакт" but are not the alias.
        #expect(vocab.apply(to: "реактор и реактивный") == "реактор и реактивный")
        #expect(vocab.apply(to: "перереакт") == "перереакт")
    }

    @Test func respectsPunctuationBoundaries() {
        #expect(vocab.apply(to: "Реакт, реакт! (реакт)") == "React, React! (React)")
    }

    @Test func canonicalFormIsIdempotent() {
        let once = vocab.apply(to: "React и Kubernetes")
        #expect(once == "React и Kubernetes")
        #expect(vocab.apply(to: once) == once)
    }

    @Test func emptyVocabularyIsNoop() {
        #expect(Vocabulary.empty.apply(to: "ничего не меняем") == "ничего не меняем")
    }

    @Test func mergingUserEntriesOverridesBuiltIn() {
        let base = Vocabulary(entries: [VocabularyEntry(canonical: "React", aliases: ["реакт"])])
        let user = Vocabulary(entries: [VocabularyEntry(canonical: "React", aliases: ["риэкт"])])
        let merged = base.merging(user)
        #expect(merged.entries.count == 1)
        #expect(merged.apply(to: "риэкт и реакт") == "React и React")
    }

    @Test func defaultGlossaryIsLargeAndConsistent() {
        let glossary = Vocabulary.defaultDeveloperGlossary
        #expect(glossary.entries.count >= 150)
        // No duplicate canonicals; no alias equals another entry's canonical (lower-cased).
        let canonicals = glossary.entries.map { $0.canonical.lowercased() }
        #expect(Set(canonicals).count == canonicals.count)
        let aliases = glossary.entries.flatMap { $0.aliases.map { $0.lowercased() } }
        #expect(Set(aliases).count == aliases.count, "duplicate aliases")
        #expect(Set(aliases).isDisjoint(with: Set(canonicals)))
        #expect(glossary.apply(to: "открой тайпскрипт файл и сделай гит пуш") == "открой TypeScript файл и сделай git push")
        #expect(glossary.apply(to: "рефакторинг юз эффект в реакте") == "рефакторинг useEffect в реакте")
    }

    /// Ordinary Russian words (and names) must not turn into product names («Купи редис» must not
    /// become «Купи Redis»).
    @Test func defaultGlossaryLeavesOrdinaryWordsAlone() {
        let glossary = Vocabulary.defaultDeveloperGlossary
        for text in [
            "Купи редис и морковку", "В зоопарке живёт питон", "Руби дрова, а я затоплю печь",
            "Купили кухонный комбайн", "Вышел сиквел фильма", "Читаю Кафка на ночь, Франц Кафка",
            "Всё в ажуре", "Ажур на платье", "Джейсон Стэйтем снялся в новом фильме",
            "Лама жуёт траву", "Далай-лама приехал", "Одна нода в кластере упала",
            "Купи эластик для шитья",
        ] {
            #expect(glossary.apply(to: text) == text, "\(text)")
        }
        // The spellings developers use for these products still map.
        #expect(glossary.apply(to: "подними постгрес и пайтон") == "подними PostgreSQL и Python")
        // Aliases that are also names map only when written in lower case (Whisper capitalizes names).
        #expect(glossary.apply(to: "положи в джейсон") == "положи в JSON")
        #expect(glossary.apply(to: "кафка опять упала") == "Kafka опять упала")
        #expect(glossary.apply(to: "Джанго Освобождённый и Дарт Вейдер") == "Джанго Освобождённый и Дарт Вейдер")
        #expect(glossary.apply(to: "Остров Котлин и писатель Бабель") == "Остров Котлин и писатель Бабель")
    }

    @Test func codableRoundTrip() throws {
        let data = try JSONEncoder().encode(vocab)
        let decoded = try JSONDecoder().decode(Vocabulary.self, from: data)
        #expect(decoded == vocab)
    }
}

@Suite struct VocabularyStoreTests {
    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("fenny-tests-\(UUID().uuidString)")
    }

    @MainActor @Test func savesAndLoadsUserVocabulary() throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = VocabularyStore(directory: dir)
        #expect(store.userVocabulary.entries.isEmpty)
        store.add(VocabularyEntry(canonical: "Fenny", aliases: ["фенни", "фени"]))
        try store.save()

        let reloaded = VocabularyStore(directory: dir)
        #expect(reloaded.userVocabulary.entries.count == 1)
        #expect(reloaded.userVocabulary.entries.first?.canonical == "Fenny")
        #expect(reloaded.effectiveVocabulary.apply(to: "запусти фени и реакт") == "запусти Fenny и React")
    }

    @MainActor @Test func canDisableBuiltInGlossary() throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = VocabularyStore(directory: dir)
        store.includesDefaultGlossary = false
        #expect(store.effectiveVocabulary.apply(to: "реакт") == "реакт")
        try store.save()
        let reloaded = VocabularyStore(directory: dir)
        #expect(reloaded.includesDefaultGlossary == false)
    }

    @MainActor @Test func removeEntry() {
        let store = VocabularyStore(directory: temporaryDirectory())
        let entry = VocabularyEntry(canonical: "X", aliases: ["икс"])
        store.add(entry)
        store.remove(id: entry.id)
        #expect(store.userVocabulary.entries.isEmpty)
    }
}
