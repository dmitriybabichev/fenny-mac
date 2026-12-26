import Foundation

/// Applies explicit, short self-corrections: "в три, нет, в четыре" → "в четыре".
///
/// Only fires when a correction marker is comma-delimited, the corrected phrase Y is at most
/// three words, and the phrase X right before the marker has the same word count and either
/// X and Y start with the same word ("в три" / "в четыре") or Y is a single sentence-final word —
/// after a bare «нет» only one of the same kind as X («три»/«четыре», «красной»/«синей»), since
/// «нет» is usually an answer («Пожалуй, нет, спасибо.»). Everything else is left alone.
enum SelfCorrection {
    private static let maxWords = 3

    /// A shared first word is evidence of a restart ("в три / в четыре") — unless it is a
    /// negation or conjunction, which start unrelated clauses all the time ("не знаю, нет, не так").
    private static let weakAnchors: Set<String> = ["не", "ни", "нет", "и", "а", "но", "или", "not", "no", "and", "but", "or"]

    // "X, нет, Y" — "нет" needs commas on both sides (otherwise it is negation).
    // "вернее"/"точнее"/"I mean"/"no wait" need a comma after and a comma or space before.
    // Whisper often drops the second comma ("в 3, нет в 4 часа"); that form (group 1) is accepted
    // only with the strongest evidence — X and Y start with the same word.
    private static let markerRegex = Rx.make(
        "(?:,\\s*(?:нет|i mean|no,?\\s+wait)\\s*,\\s*|(?:,\\s*|\\s)(?:вернее|точнее)\\s*,\\s*|(,\\s*нет\\s+)(?!,))")

    static func apply(_ input: String) -> String {
        var text = input
        var searchFrom = 0
        for _ in 0..<5 {
            let ns = text as NSString
            guard searchFrom < ns.length,
                  let match = markerRegex.value.firstMatch(in: text, range: NSRange(location: searchFrom, length: ns.length - searchFrom))
            else { break }
            let prefix = ns.substring(to: match.range.location)
            let suffix = ns.substring(from: match.range.location + match.range.length)
            let commaless = match.range(at: 1).location != NSNotFound
            // «вернее», «точнее», «I mean», «no wait» say "correction" outright; a bare «нет» does not.
            let explicitMarker = !ns.substring(with: match.range).lowercased().contains("нет")
            // Clause-level match first; when Y runs on past the replaced phrase ("в 3, нет, в 4 часа")
            // fall back to the shared-first-word search, which is strict enough on its own.
            let corrected = commaless
                ? correctSameStart(prefix: prefix, suffix: suffix)
                : correct(prefix: prefix, suffix: suffix, explicitMarker: explicitMarker)
                    ?? correctSameStart(prefix: prefix, suffix: suffix)
            if let corrected {
                text = corrected
                searchFrom = 0
            } else {
                searchFrom = match.range.location + match.range.length
            }
        }
        return text
    }

    /// Comma-delimited marker: Y runs to the end of its clause.
    private static func correct(prefix: String, suffix: String, explicitMarker: Bool) -> String? {
        let suffixWords = suffix.words
        var yCount = 0
        for word in suffixWords {
            yCount += 1
            if word.endsWithClausePunctuation { break }
            if yCount > maxWords { return nil }
        }
        guard yCount >= 1, yCount <= maxWords else { return nil }
        let y = Array(suffixWords.prefix(yCount))
        if y[0].wordKey == "говоря" { return nil } // "точнее говоря" is elaboration, not correction

        let prefixWords = prefix.trimmed.words
        guard let x = tail(of: prefixWords, count: yCount) else { return nil }

        let sameStart = isSameStart(x, y)
        // A lone replacement word is only trusted when it closes the sentence
        // ("красной, нет, синей."), not mid-sentence ("нет, серьёзно, это долго").
        let yIsSentenceFinal = yCount == suffixWords.count
            || y.last.map { ".!?…".contains($0.last!) } == true
        // After a bare «нет» the lone word must also be the same kind of word as the one it replaces:
        // «нет» is far more often an answer («Пожалуй, нет, спасибо.») than a correction.
        let loneWordReplaces = yCount == 1 && yIsSentenceFinal
            && (explicitMarker || isSameKind(x[0], y[0]))
        guard sameStart || loneWordReplaces else { return nil }
        return rebuild(prefixWords: prefixWords, x: x, y: y, rest: suffixWords.dropFirst(yCount))
    }

    /// Could `y` replace `x` («три»/«четыре», «3»/«4», «красной»/«синей»)? Both numbers, or two
    /// inflected words of 3+ letters with the same last two letters or the same adjective-ending
    /// group — what a slip of the tongue in the same slot looks like. «Пожалуй»/«спасибо»,
    /// «ему»/«никогда» are not.
    static func isSameKind(_ x: String, _ y: String) -> Bool {
        let a = x.strippingTrailingPunctuation.wordKey
        let b = y.strippingTrailingPunctuation.wordKey
        if isNumber(a) && isNumber(b) { return true }
        guard a.count >= 3, b.count >= 3, a.allSatisfy(\.isLetter), b.allSatisfy(\.isLetter),
              !answerWords.contains(a), !answerWords.contains(b) else { return false }
        if a.suffix(2) == b.suffix(2) { return true }
        return adjectiveEndingGroups.contains { group in
            group.contains { a.hasSuffix($0) } && group.contains { b.hasSuffix($0) }
        }
    }

    /// Hard/soft variants of one adjective case ending («красной»/«синей», «красный»/«синий»).
    private static let adjectiveEndingGroups: [Set<String>] = [
        ["ой", "ей"], ["ый", "ий"], ["ая", "яя"], ["ое", "ее"], ["ые", "ие"], ["ую", "юю"],
        ["ым", "им"], ["ых", "их"], ["ого", "его"], ["ому", "ему"], ["ыми", "ими"],
    ]

    /// Words that go with «нет» as an answer («Скорее, нет, наверное.»), never a corrected slot.
    private static let answerWords: Set<String> = [
        "пожалуй", "наверное", "скорее", "конечно", "спасибо", "извини", "извините", "увы", "никогда",
        "точно", "правда", "серьезно", "кажется", "думаю", "видимо", "вероятно", "возможно", "однозначно",
        "определенно", "пока", "уже", "еще", "совсем", "вообще", "нисколько",
    ]

    private static func isNumber(_ word: String) -> Bool {
        if let first = word.first, first.isNumber, word.allSatisfy({ $0.isNumber || ".,:".contains($0) }) { return true }
        return numberWords.contains(word)
    }

    private static let numberWords: Set<String> = [
        "ноль", "один", "одна", "одно", "два", "две", "три", "четыре", "пять", "шесть", "семь", "восемь",
        "девять", "десять", "одиннадцать", "двенадцать", "пятнадцать", "двадцать", "тридцать", "сорок",
        "пятьдесят", "сто", "двести", "триста", "тысяча", "полтора", "полторы",
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
        "eleven", "twelve", "twenty", "hundred",
    ]

    /// Marker without the second comma ("в 3, нет в 4 часа"): Y may end mid-clause, so try every
    /// length up to `maxWords` and accept only an X/Y pair that starts with the same word.
    private static func correctSameStart(prefix: String, suffix: String) -> String? {
        let suffixWords = suffix.words
        let prefixWords = prefix.trimmed.words
        var clauseLength = 0
        for word in suffixWords {
            clauseLength += 1
            if word.endsWithClausePunctuation || clauseLength == maxWords { break }
        }
        for count in 1...max(1, clauseLength) where count <= suffixWords.count {
            let y = Array(suffixWords.prefix(count))
            guard let x = tail(of: prefixWords, count: count), isSameStart(x, y) else { continue }
            return rebuild(prefixWords: prefixWords, x: x, y: y, rest: suffixWords.dropFirst(count))
        }
        return nil
    }

    /// X: the last `count` words of the prefix, all within one clause.
    private static func tail(of prefixWords: [String], count: Int) -> [String]? {
        guard prefixWords.count >= count else { return nil }
        let x = Array(prefixWords.suffix(count))
        if x.contains(where: \.endsWithClausePunctuation) { return nil }
        return x
    }

    private static func isSameStart(_ x: [String], _ y: [String]) -> Bool {
        let anchor = y[0].strippingTrailingPunctuation.wordKey
        return x[0].wordKey == anchor && !weakAnchors.contains(anchor)
    }

    private static func rebuild(prefixWords: [String], x: [String], y: [String], rest: ArraySlice<String>) -> String {
        let keptPrefix = prefixWords.dropLast(y.count).joined(separator: " ")
        var replacement = y
        if keptPrefix.isEmpty || keptPrefix.last.map({ ".!?…".contains($0) }) == true,
           x[0].first?.isUppercase == true || keptPrefix.isEmpty {
            replacement[0] = TextFormatter.capitalizedWord(replacement[0], vocabulary: nil)
        }
        return ([keptPrefix] + replacement + rest).filter { !$0.isEmpty }.joined(separator: " ")
    }
}
