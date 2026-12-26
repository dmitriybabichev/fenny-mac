import Foundation

/// Small regex helpers shared by the rule cleaner. Patterns are compiled once (static lets).
enum Rx {
    static func make(_ pattern: String, _ options: NSRegularExpression.Options = [.caseInsensitive]) -> RegexBox {
        RegexBox(try! NSRegularExpression(pattern: pattern, options: options))
    }

    /// Replaces each match with the string returned by `replacement`.
    static func replace(_ text: String, _ regex: RegexBox,
                        _ replacement: (NSTextCheckingResult, NSString) -> String) -> String {
        let ns = text as NSString
        let matches = regex.value.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        var result = ""
        var cursor = 0
        for match in matches {
            result += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            result += replacement(match, ns)
            cursor = match.range.location + match.range.length
        }
        result += ns.substring(from: cursor)
        return result
    }

    static func replace(_ text: String, _ regex: RegexBox, with template: String) -> String {
        let ns = text as NSString
        return regex.value.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: template)
    }

    static func group(_ i: Int, _ match: NSTextCheckingResult, _ ns: NSString) -> String {
        let r = match.range(at: i)
        return r.location == NSNotFound ? "" : ns.substring(with: r)
    }
}

extension String {
    /// Lower-cased, ё folded to е — the key used to compare words.
    var wordKey: String { lowercased().replacingOccurrences(of: "ё", with: "е") }

    var isCyrillicWord: Bool {
        first.map { ("\u{0400}"..."\u{04FF}").contains($0) } ?? false
    }

    /// Pure lower-case ASCII letters (the only Latin words we dare to capitalize).
    var isPlainLowercaseLatin: Bool {
        !isEmpty && allSatisfy { ("a"..."z").contains($0) }
    }

    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Whitespace-separated tokens.
    var words: [String] { split(whereSeparator: \.isWhitespace).map(String.init) }

    /// Token without trailing punctuation.
    var strippingTrailingPunctuation: String {
        var s = Substring(self)
        while let last = s.last, ",.;:!?…".contains(last) { s.removeLast() }
        return String(s)
    }

    var endsWithClausePunctuation: Bool {
        last.map { ",.;:!?…".contains($0) } ?? false
    }
}
