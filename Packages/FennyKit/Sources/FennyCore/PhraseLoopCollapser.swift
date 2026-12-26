import Foundation

/// Whisper's classic failure: a decoding loop that repeats one word or short phrase until the token budget
/// runs out («React, Redis, Kafka, Vue, Kafka, Vue, Kafka, Vue, …»). Live speech almost never repeats the
/// same word 5+ times or the same 2–6 word phrase 4+ times back to back, so such a run is cut to its first
/// occurrence (a trailing partial repeat goes too). Not the cleaner's `RepetitionCollapser` (single-word
/// stutters, «я я я думаю»): this one is for the recognizer's loops and runs on its output.
/// A loop can also run without spaces («NestJS.T.JS.T.JS.T.JS…», one huge "word"): a 2–12 character unit
/// repeated 6+ times back to back over 40+ characters inside one word is cut the same way.
public enum PhraseLoopCollapser {
    public static let maxPhraseWords = 6
    static let maxUnitLength = 12
    static let minUnitRepeats = 6
    static let minUnitSpan = 40

    /// Text with every looped run collapsed, and whether anything was cut.
    public static func collapse(_ text: String) -> (text: String, collapsed: Bool) {
        var words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        var collapsed = false
        for index in words.indices {
            if let cut = collapseInsideWord(words[index]) {
                words[index] = cut
                collapsed = true
            }
        }
        guard words.count >= 5 || collapsed else { return (text, false) }
        let keys = words.map(normalized)
        var kept: [String] = []
        var i = 0
        while i < words.count {
            var cut: (phrase: Int, end: Int)?
            // Phrase lengths that still fit twice in what is left (none near the end).
            for n in stride(from: 1, through: min(maxPhraseWords, (words.count - i) / 2), by: 1) {
                let phrase = keys[i..<(i + n)]
                guard !phrase.contains("") else { continue }
                var repeats = 1
                var j = i + n
                while j + n <= words.count, keys[j..<(j + n)].elementsEqual(phrase) {
                    repeats += 1
                    j += n
                }
                guard repeats >= (n == 1 ? 5 : 4) else { continue }
                // A partial repeat right after the run is part of the loop too.
                var tail = 0
                while tail < n, j + tail < words.count, keys[j + tail] == phrase[phrase.startIndex + tail] { tail += 1 }
                cut = (n, j + tail)
                break
            }
            if let cut {
                kept.append(contentsOf: words[i..<(i + cut.phrase)])
                i = cut.end
                collapsed = true
            } else {
                kept.append(words[i])
                i += 1
            }
        }
        guard collapsed else { return (text, false) }
        var result = kept.joined(separator: " ")
        // The loop usually ends mid-list («…, Kafka, Vue,»): close the sentence instead of leaving a comma.
        while let last = result.last, ",;:—-".contains(last) { result.removeLast() }
        result = result.trimmingCharacters(in: .whitespaces)
        if let last = result.last, !".!?…".contains(last) { result += "." }
        return (result, true)
    }

    /// The word with each run of a repeated character unit cut to one copy (a trailing partial copy goes
    /// too), or nil when it has none. Short repeats («хахахаха», «1.1.1.1», «------») stay.
    static func collapseInsideWord(_ word: String) -> String? {
        let chars = Array(word)
        guard chars.count >= minUnitSpan else { return nil }
        var kept: [Character] = []
        var cutAny = false
        var i = 0
        while i < chars.count {
            var cutEnd: Int?
            var unitLength = 0
            for u in 2...maxUnitLength where i + u * minUnitRepeats <= chars.count {
                var repeats = 1
                var j = i + u
                while j + u <= chars.count, chars[j..<(j + u)].elementsEqual(chars[i..<(i + u)]) {
                    repeats += 1
                    j += u
                }
                guard repeats >= minUnitRepeats, repeats * u >= minUnitSpan else { continue }
                var tail = 0
                while tail < u, j + tail < chars.count, chars[j + tail] == chars[i + tail] { tail += 1 }
                cutEnd = j + tail
                unitLength = u
                break
            }
            if let cutEnd {
                kept.append(contentsOf: chars[i..<(i + unitLength)])
                i = cutEnd
                cutAny = true
            } else {
                kept.append(chars[i])
                i += 1
            }
        }
        return cutAny ? String(kept) : nil
    }

    /// Case- and punctuation-insensitive word key («Vue,» == «vue»).
    private static func normalized(_ word: String) -> String {
        word.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.symbols))
    }
}
