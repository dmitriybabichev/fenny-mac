import Foundation

/// Removes filler words only in positions where they are unambiguously fillers.
/// Policy: no false positives over catching every filler — when in doubt the word stays.
enum FillerRemover {
    /// Hesitation sounds: never real words, removed anywhere. Whisper spells them in many ways
    /// ("Ээээ", "Э-ээ", "Эм", "Ммм", "Хм", "А-а-а", "Um", "Uhh", "Erm", "Hmm"), so every
    /// alternative allows arbitrary elongation and hyphenated repeats.
    ///
    /// Deliberately absent: a bare "а" (a real word — only hyphenated/elongated forms count) and
    /// "мм"/"mm" right after a number (millimetres; see `unitGuard`).
    private static let hesitationCore = [
        "э+м*(?:-+э+м*)*",          // э, эээ, эм, э-э, э-ээ-э, эммм
        "м{2,}(?:-+м+)*",           // мм, ммм, м-м-м
        "х+м+(?:-+х*м+)*",          // хм, хмм, хм-м
        "а{3,}|а(?:-+а+)+",         // ааа, а-а-а (not a lone "а")
        "u{2,}m+|u+m{2,}|u+m+(?:-+u*m+)+", // uum, umm, um-um (a plain "um" is `ambiguousUm`)
        "u+h+m*(?:-+u*h+m*)*",      // uh, uhh, uhm, uh-uh
        "e+r+m+",                   // erm, errm
        "h+m+(?:-+h*m+)*",          // hm, hmm, hm-m
        "m+h+m+",                   // mhm
        // es / de / fr / pt hesitations (only sounds that are never words; a bare "eh" and "hum" are
        // left alone: "¿eh?", "to hum")
        "ä+h+m*(?:-+ä*h+m*)*",      // äh, ähm, äh-äh
        "ö+h+m*",                   // öh, öhm
        "e+u+h+",                   // euh, euuh
        "e{2,}h+|e+h{2,}",          // eeh, ehh (Spanish/Portuguese elongated "eh")
        "h+u+m{2,}",                // humm
        "m{3,}",                    // mmm (Latin; "mm" stays: millimetres)
    ]

    /// Hesitations that are also words: a plain "um" (German "um 10 Uhr", Portuguese "um relatório") and
    /// French "heu" (German "das Heu"). Removed only when neither German nor Portuguese is in play.
    private static let ambiguous = [
        "um",
        "h+e+u+",                   // heu
    ]

    private static let hesitation = (hesitationCore + ambiguous).joined(separator: "|")
    private static let hesitationKeepingUm = hesitationCore.joined(separator: "|")

    /// Lexical fillers removed when sentence-initial followed by a comma,
    /// comma-delimited, or sentence-final after a comma.
    private static let lexical = [
        "ну вот", "ну", "вот", "короче говоря", "короче", "как бы", "типа", "это самое",
        "в общем", "так сказать", "собственно говоря", "собственно", "you know",
    ]
    /// Removed only when sentence-initial followed by a comma.
    private static let initialOnly = ["значит", "well"]
    /// Removed only when comma-delimited or sentence-final (too ambiguous elsewhere).
    private static let delimitedOnly = ["like"]

    private static func alt(_ words: [String]) -> String {
        words.map { NSRegularExpression.escapedPattern(for: $0).replacingOccurrences(of: " ", with: "\\s+") }
            .joined(separator: "|")
    }

    /// Not glued to a word, a digit or an apostrophe ("I'm" must not lose its "m").
    private static let boundaryBefore = "(?<![\\p{L}\\p{N}'’-])"
    private static let boundaryAfter = "(?![\\p{L}\\p{N}'’-])"
    /// "5 мм" / "10mm" is a unit, not a hesitation (bounded lookbehind: ICU requires a max length).
    private static let unitGuard = "(?<!\\p{N}\\s{0,2})"

    /// The compiled patterns for one hesitation set (with or without a plain "um").
    private struct Rules: Sendable {
        let initial, hesitationSentence, delimited, delimitedBeforeMarker, final, bare: RegexBox

        init(hesitation: String) {
            // A lone "м" is how Whisper sometimes writes "ммм" — but also the metre ("5 м"), so it only
            // counts when set off by commas, never bare.
            let punctuated = "\(hesitation)|м"
            let initialFiller = "(?:\(punctuated)|\(FillerRemover.alt(lexical + initialOnly)))"
            let delimitedFiller = "(?:\(punctuated)|\(FillerRemover.alt(lexical + delimitedOnly)))"
            // Sentence-initial: "^Ну, " / ". Ну, " / "Ээээ, ну короче, " → keep the boundary (group 1).
            // Whisper strings fillers together with or without commas, so a chain is allowed as long as
            // the last one is followed by a comma.
            initial = Rx.make(
                "(^|[.!?…]\\s+)(?:\(initialFiller)\(boundaryAfter)\\s*,?\\s+)*\(initialFiller)\(boundaryAfter)\\s*,\\s*")
            // A hesitation Whisper punctuated as its own sentence: "Эээ. Привет" → "Привет".
            hesitationSentence = Rx.make(
                "(^|[.!?…]\\s+)(?:\(hesitation))\(boundaryAfter)(?:\\s*[.!?…,])+\\s*")
            // Comma-delimited: ", как бы, " → single space (both commas were produced by the filler)…
            delimited = Rx.make(",\\s*\(delimitedFiller)\(boundaryAfter)\\s*,\\s*")
            // …except right before a self-correction marker, whose leading comma must survive
            // ("в src, хм, нет, в lib" → "в src, нет, в lib").
            delimitedBeforeMarker = Rx.make(
                ",\\s*\(delimitedFiller)\(boundaryAfter)\\s*,\\s*(?=(?:нет|вернее|точнее|i mean|no,?\\s+wait)\\s*,)")
            // Sentence-final: ", вот." → "."
            final = Rx.make(",\\s*\(delimitedFiller)\(boundaryAfter)\\s*(?=[.!?…]|$)")
            // Bare hesitation anywhere, with the whitespace after it.
            bare = Rx.make("\(boundaryBefore)\(unitGuard)(?:\(hesitation))\(boundaryAfter)\\s*")
        }
    }

    private static let rules = Rules(hesitation: hesitation)
    private static let rulesKeepingUm = Rules(hesitation: hesitationKeepingUm)

    /// `languages`: the user's dictation languages (Whisper codes); empty = unknown (Russian/English rules).
    static func apply(_ input: String, languages: [String] = []) -> String {
        let r = languages.contains("de") || languages.contains("pt") ? rulesKeepingUm : rules
        var text = input
        for _ in 0..<3 {
            let before = text
            text = Rx.replace(text, r.initial) { m, ns in Rx.group(1, m, ns) }
            text = Rx.replace(text, r.hesitationSentence) { m, ns in Rx.group(1, m, ns) }
            text = Rx.replace(text, r.delimitedBeforeMarker, with: ", ")
            text = Rx.replace(text, r.delimited, with: " ")
            text = Rx.replace(text, r.final, with: "")
            text = Rx.replace(text, r.bare, with: "")
            if text == before { break }
        }
        return text
    }
}
