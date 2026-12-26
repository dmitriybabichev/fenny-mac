import Foundation

/// Whitespace/punctuation normalization, sentence capitalization, terminal punctuation.
enum TextFormatter {
    private static let multiSpace = Rx.make("\\s+", [])
    private static let spaceBeforePunct = Rx.make("\\s+([,.;:!?…])", [])
    private static let commaBeforeLetter = Rx.make(",(?=\\p{L})", [])
    private static let doubleComma = Rx.make(",(?:\\s*,)+", [])
    private static let commaBeforeTerminal = Rx.make("[,;:]\\s*(?=[.!?…])", [])
    private static let leadingJunk = Rx.make("^[\\s,;:]+", [])
    private static let onlyPunctuation = Rx.make("^[\\s\\p{P}]*$", [])
    // A word at the start or after sentence punctuation (group 1 = preceding text incl. space).
    private static let sentenceStart = Rx.make("(^|[.!?…]\\s+)([\\p{L}][\\p{L}\\p{N}.'’_/-]*)", [])
    private static let dottedAbbreviation = Rx.make("(?:^|\\s)(?:\\p{L}\\.)+\\p{L}?\\.?$", [])

    /// Characters that mark a token as code-like (path, identifier, expression).
    private static let codeLike = CharacterSet(charactersIn: "./\\_()[]{}=<>@#$%^&*|~`")

    static func normalize(_ input: String) -> String {
        var text = Rx.replace(input, multiSpace, with: " ").trimmed
        text = Rx.replace(text, spaceBeforePunct, with: "$1")
        text = Rx.replace(text, doubleComma, with: ",")
        text = Rx.replace(text, commaBeforeTerminal, with: "")
        text = Rx.replace(text, commaBeforeLetter, with: ", ")
        text = Rx.replace(text, leadingJunk, with: "")
        if onlyPunctuation.value.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil {
            return ""
        }
        return text.trimmed
    }

    /// Capitalizes the first word of the text and of every sentence, unless the word looks like
    /// an identifier (mixed case, digits, code characters), is a Latin vocabulary term, or
    /// follows a dotted abbreviation ("т.е. надо").
    static func capitalizeSentenceStarts(_ text: String, vocabulary: Vocabulary?) -> String {
        Rx.replace(text, sentenceStart) { m, ns in
            let lead = Rx.group(1, m, ns)
            let word = Rx.group(2, m, ns)
            let before = ns.substring(to: m.range.location)
            let precedingAbbreviation = dottedAbbreviation.value.firstMatch(
                in: before, range: NSRange(location: 0, length: (before as NSString).length)) != nil
            if precedingAbbreviation { return lead + word }
            return lead + capitalizedWord(word, vocabulary: vocabulary)
        }
    }

    static func capitalizedWord(_ word: String, vocabulary: Vocabulary?) -> String {
        guard let first = word.first, first.isLowercase else { return word }
        if word.isCyrillicWord {
            return first.uppercased() + word.dropFirst()
        }
        // "let's" / "don’t" are plain words too; the apostrophe is not a code character.
        let core = word.strippingTrailingPunctuation.filter { $0 != "'" && $0 != "’" }
        guard core.isPlainLowercaseLatin else { return word }
        if let vocabulary, vocabulary.containsTermToken(core) { return word }
        return first.uppercased() + word.dropFirst()
    }

    /// Adds a period to multi-word text that ends in a letter/digit, unless the last token looks
    /// like code (a path, identifier, expression) — a stray period there could break a command.
    static func ensureTerminalPunctuation(_ text: String) -> String {
        let tokens = text.words
        guard tokens.count >= 2, let last = text.last else { return text }
        guard last.isLetter || last.isNumber || ")]}»\"'”’".contains(last) else { return text }
        let lastToken = tokens.last!
        let isNumber = lastToken.allSatisfy { $0.isNumber || $0 == "." || $0 == "," }
        if !isNumber, lastToken.unicodeScalars.contains(where: { codeLike.contains($0) }) { return text }
        return text + "."
    }
}

extension Vocabulary {
    /// True when `word` equals a canonical term or one of the tokens of a multi-word term
    /// (case-insensitive) — e.g. "git" for "git push".
    func containsTermToken(_ word: String) -> Bool {
        let key = word.lowercased()
        for entry in entries {
            let canonical = entry.canonical.lowercased()
            if canonical == key { return true }
            if canonical.contains(" "), canonical.split(separator: " ").contains(where: { $0 == key }) { return true }
        }
        return false
    }
}
