import Foundation

// Learn-from-corrections detection.
// Pure logic: the field text read by FennySystem's CorrectionWatcher is fed in here, kept in memory only,
// never logged.

/// A suggested dictionary pair: `old` as Fenny inserted it, `new` as the user typed it.
public struct CorrectionCandidate: Sendable, Equatable, Hashable {
    public let old: String
    public let new: String
    /// The edited words begin a sentence of the inserted text (a capital there says nothing).
    /// Not part of equality: the same edit is the same candidate.
    public let atSentenceStart: Bool

    public init(old: String, new: String, atSentenceStart: Bool = false) {
        self.old = old
        self.new = new
        self.atSentenceStart = atSentenceStart
    }

    public static func == (a: Self, b: Self) -> Bool { a.old == b.old && a.new == b.new }
    public func hash(into h: inout Hasher) { h.combine(old); h.combine(new) }
}

/// What one read of the field says about the inserted text.
public enum CorrectionObservation: Sendable, Equatable {
    /// The inserted text is there, word for word.
    case unchanged
    /// The inserted text is there with one edit that looks like a vocabulary fix.
    case candidate(CorrectionCandidate)
    /// The inserted text is there but edited in a way that is not a vocabulary fix.
    case noCandidate
    /// The inserted text can no longer be found (message sent, field cleared, rewritten).
    case vanished
}

/// Locates the inserted text T in the focused field's text and classifies the user's edit.
public struct CorrectionDetector: Sendable {
    /// A word of the text: `text` as written, `key` lowercased with ё→е (for matching).
    public struct Token: Sendable, Equatable {
        public let text: String
        public let key: String
    }

    /// Where T was found in the baseline read.
    struct Anchor: Sendable, Equatable {
        var index: Int
        var left: String?
        var right: String?
    }

    /// Max words in each side of the changed block.
    static let maxBlockWords = 3
    /// Max approximate-match cost when locating T.
    static let maxLocateCost = 3

    let inserted: [Token]
    /// Indices of inserted tokens that start a sentence (the first one, and any after . ! ? …).
    let sentenceStarts: Set<Int>
    private(set) var anchor: Anchor?

    /// Nil when the inserted text has no words.
    public init?(insertedText: String) {
        let tokens = Self.tokenize(insertedText)
        guard !tokens.isEmpty else { return nil }
        inserted = tokens
        sentenceStarts = Self.sentenceStarts(in: insertedText)
    }

    /// Token indices (as `tokenize` counts them) that begin a sentence.
    static func sentenceStarts(in text: String) -> Set<Int> {
        var starts: Set<Int> = [0]
        var index = 0
        var inWord = false
        var sawBreak = false
        let chars = Array(text)
        for (i, c) in chars.enumerated() {
            let joins = inWord && innerJoiners.contains(c) && i + 1 < chars.count && isWordChar(chars[i + 1])
            if isWordChar(c) || joins {
                if !inWord {
                    if sawBreak { starts.insert(index) }
                    sawBreak = false
                    inWord = true
                }
            } else {
                if inWord { index += 1; inWord = false }
                if ".!?…".contains(c) { sawBreak = true }
            }
        }
        return starts
    }

    /// Whether the baseline has been captured.
    public var hasBaseline: Bool { anchor != nil }

    /// Finds T word for word in `text` (the last occurrence) and remembers its position and neighbours.
    /// Returns false when T is not there yet.
    @discardableResult
    public mutating func captureBaseline(from text: String) -> Bool {
        let tokens = Self.tokenize(text)
        let m = inserted.count
        guard tokens.count >= m else { return false }
        let keys = inserted.map(\.key)
        var found: Int?
        for s in stride(from: tokens.count - m, through: 0, by: -1) {
            var match = true
            for i in 0..<m where tokens[s + i].key != keys[i] { match = false; break }
            if match { found = s; break }
        }
        guard let s = found else { return false }
        anchor = Anchor(index: s,
                        left: s > 0 ? tokens[s - 1].key : nil,
                        right: s + m < tokens.count ? tokens[s + m].key : nil)
        return true
    }

    /// Classifies the current text. Requires a captured baseline (otherwise `.vanished`).
    public mutating func observe(_ text: String) -> CorrectionObservation {
        guard let anchor else { return .vanished }
        let tokens = Self.tokenize(text)
        guard let span = locate(in: tokens, anchor: anchor) else { return .vanished }
        self.anchor?.index = span.lowerBound
        return classify(Array(tokens[span]))
    }

    // MARK: - Location

    /// Max cost for locating T: ≤ 3 and ≤ 40 % of |T| (rounded up so a one-word T can still change).
    static func allowedCost(for m: Int) -> Int {
        min(maxLocateCost, Int((Double(m) * 0.4).rounded(.up)))
    }

    /// Word-level approximate (semi-global) match of T in `tokens`; the best span by cost, then
    /// length closest to |T|, then nearest to the anchor. Short T (≤ 3 words) also needs a matching
    /// neighbour.
    func locate(in tokens: [Token], anchor: Anchor) -> Range<Int>? {
        let m = inserted.count
        let n = tokens.count
        guard n > 0 else { return nil }
        let allowed = Self.allowedCost(for: m)
        let pattern = inserted.map(\.key)
        let text = tokens.map(\.key)

        // Sellers: D[0][j] = 0, so a match may start anywhere; the last row gives the cost per end.
        var prev = [Int](repeating: 0, count: n + 1)
        var cur = [Int](repeating: 0, count: n + 1)
        for i in 1...m {
            cur[0] = i
            for j in 1...n {
                let sub = prev[j - 1] + (pattern[i - 1] == text[j - 1] ? 0 : 1)
                cur[j] = min(sub, prev[j] + 1, cur[j - 1] + 1)
            }
            swap(&prev, &cur)
        }

        struct Hit { let range: Range<Int>; let cost: Int }
        var hits: [Hit] = []
        var seen = Set<Int>()  // start * (n + 1) + end
        for end in 1...n where prev[end] <= allowed {
            for length in max(1, m - allowed)...(m + allowed) {
                let start = end - length
                guard start >= 0, seen.insert(start * (n + 1) + end).inserted else { continue }
                let cost = Self.wordDistance(pattern, text[start..<end], cap: allowed)
                guard cost <= allowed else { continue }
                if m <= 3 {
                    let left = start > 0 ? text[start - 1] : nil
                    let right = end < n ? text[end] : nil
                    guard left == anchor.left || right == anchor.right else { continue }
                }
                hits.append(Hit(range: start..<end, cost: cost))
            }
        }
        return hits.min { a, b in
            if a.cost != b.cost { return a.cost < b.cost }
            let la = abs(a.range.count - m), lb = abs(b.range.count - m)
            if la != lb { return la < lb }
            return abs(a.range.lowerBound - anchor.index) < abs(b.range.lowerBound - anchor.index)
        }?.range
    }

    /// Levenshtein distance over words; returns `cap + 1` as soon as it must exceed `cap`.
    static func wordDistance(_ a: [String], _ b: ArraySlice<String>, cap: Int) -> Int {
        let b = Array(b)
        if abs(a.count - b.count) > cap { return cap + 1 }
        if a.isEmpty || b.isEmpty { return max(a.count, b.count) }
        var prev = Array(0...b.count)
        var cur = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            cur[0] = i
            var rowMin = cur[0]
            for j in 1...b.count {
                cur[j] = min(prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1), prev[j] + 1, cur[j - 1] + 1)
                rowMin = min(rowMin, cur[j])
            }
            if rowMin > cap { return cap + 1 }
            swap(&prev, &cur)
        }
        return prev[b.count]
    }

    // MARK: - Classification

    /// Aligns T with the located span: the differences must be one contiguous block of 1…3 → 1…3 words.
    func classify(_ span: [Token]) -> CorrectionObservation {
        let old = inserted.map(\.text)
        let new = span.map(\.text)
        var prefix = 0
        while prefix < old.count, prefix < new.count, old[prefix] == new[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < old.count - prefix, suffix < new.count - prefix,
              old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
        let oldBlock = Array(old[prefix..<(old.count - suffix)])
        let newBlock = Array(new[prefix..<(new.count - suffix)])
        if oldBlock.isEmpty && newBlock.isEmpty { return .unchanged }
        guard (1...Self.maxBlockWords).contains(oldBlock.count),
              (1...Self.maxBlockWords).contains(newBlock.count) else { return .noCandidate }
        // A word on both sides of the block means two separate edits around it.
        guard Set(oldBlock).isDisjoint(with: newBlock) else { return .noCandidate }
        let oldPhrase = oldBlock.joined(separator: " ")
        let newPhrase = newBlock.joined(separator: " ")
        guard Self.isVocabularyFix(old: oldPhrase, new: newPhrase) else { return .noCandidate }
        return .candidate(CorrectionCandidate(old: oldPhrase, new: newPhrase,
                                              atSentenceStart: sentenceStarts.contains(prefix)))
    }

    /// The structural part: does old → new look like fixing a misheard name/term (not a rewrite)?
    /// A same-script candidate still has to pass the spelling gate (`passesSpellingGate`) before it is
    /// learned — that part needs a dictionary, so the caller applies it (on the main actor, NSSpellChecker).
    public static func isVocabularyFix(old: String, new: String) -> Bool {
        guard old != new, (2...40).contains(new.count), new.contains(where: \.isLetter) else { return false }
        if isCaseOnly(old: old, new: new) {
            // Capitalizing says nothing (a new sentence, emphasis: «как» → «Как», «кира» → «Кира»). Only a
            // term's own casing of an all-lowercase word counts (iphone → iPhone, vscode → VSCode).
            return old == old.lowercased() && hasInnerUppercase(new)
        }
        var a = fold(old), b = fold(new)
        if scriptsDiffer(old: old, new: new) {
            a = transliterate(a)
            b = transliterate(b)
        }
        let maxLen = max(a.count, b.count)
        let distance = damerauLevenshtein(Array(a), Array(b))
        return distance >= 1 && distance <= max(1, maxLen / 2)
    }

    /// The full rule: structural checks plus the spelling gate. `isKnownWord` answers whether a word is
    /// a real dictionary word.
    public static func isVocabularyFix(old: String, new: String, isKnownWord: (String) -> Bool) -> Bool {
        isVocabularyFix(old: old, new: new) && passesSpellingGate(old: old, new: new, isKnownWord: isKnownWord)
    }

    /// Whether old → new must pass the spelling gate: same script and not a case-only edit. Another
    /// alphabet (реакт → React, чат жпт → ChatGPT) is never grammar; case-only edits were already
    /// limited to inner uppercase.
    public static func needsSpellingGate(old: String, new: String) -> Bool {
        !scriptsDiffer(old: old, new: new) && !isCaseOnly(old: old, new: new)
    }

    /// Same-script edits are names/terms only when at least one word of the new phrase is not a real
    /// dictionary word (маккккачи, Киря, кубер, useEffect). All real words (сделаю, there, Москве, Как):
    /// grammar or a typo — not vocabulary. Words with digits or inner uppercase count as unknown (terms).
    ///
    /// Second path, for names the dictionary happens to know (Fanny → Fenny: «fenny» is an English word):
    /// a capitalized word fixed into another capitalized word mid-sentence is a name — unless only its
    /// ending changed (Москва → Москве, Иван → Ивану: case forms).
    public static func passesSpellingGate(old: String, new: String, atSentenceStart: Bool = false,
                                          isKnownWord: (String) -> Bool) -> Bool {
        guard needsSpellingGate(old: old, new: new) else { return true }
        let hasUnknownWord = tokenize(new).contains { token in
            hasInnerUppercase(token.text) || token.text.contains(where: \.isNumber) || !isKnownWord(token.text)
        }
        if hasUnknownWord { return true }
        return !atSentenceStart && startsUppercase(old) && startsUppercase(new) && !onlyEndingChanged(old, new)
    }

    static func startsUppercase(_ s: String) -> Bool {
        s.first(where: \.isLetter)?.isUppercase == true
    }

    /// The words differ only in their last 3 characters (an ending), sharing a stem of 2+ letters.
    static func onlyEndingChanged(_ old: String, _ new: String) -> Bool {
        let a = Array(key(old)), b = Array(key(new))
        var p = 0
        while p < a.count, p < b.count, a[p] == b[p] { p += 1 }
        return p >= 2 && a.count - p <= 3 && b.count - p <= 3
    }

    static func isCaseOnly(old: String, new: String) -> Bool {
        old.lowercased() == new.lowercased()
    }

    static func scriptsDiffer(old: String, new: String) -> Bool {
        hasCyrillic(old) != hasCyrillic(new) || hasLatin(old) != hasLatin(new)
    }

    /// An uppercase letter after the first letter (useEffect, VSCode, McDonald).
    static func hasInnerUppercase(_ s: String) -> Bool {
        s.filter(\.isLetter).dropFirst().contains(where: \.isUppercase)
    }

    // MARK: - Tokenizer

    /// Words: runs of letters/digits plus inner `-'’_.`; everything else separates (punctuation,
    /// box drawing, newlines), so terminal wrapping and frames don't matter.
    public static func tokenize(_ text: String) -> [Token] {
        let chars = Array(text)
        var tokens: [Token] = []
        var current = ""
        func flush() {
            if !current.isEmpty { tokens.append(Token(text: current, key: key(current))) }
            current = ""
        }
        for (i, c) in chars.enumerated() {
            if isWordChar(c) {
                current.append(c)
            } else if !current.isEmpty, innerJoiners.contains(c), i + 1 < chars.count, isWordChar(chars[i + 1]) {
                current.append(c)
            } else {
                flush()
            }
        }
        flush()
        return tokens
    }

    private static let innerJoiners: Set<Character> = ["-", "'", "’", "_", "."]

    private static func isWordChar(_ c: Character) -> Bool { c.isLetter || c.isNumber }

    static func key(_ word: String) -> String {
        word.lowercased().replacingOccurrences(of: "ё", with: "е")
    }

    /// Lowercased, ё→е, whitespace dropped.
    static func fold(_ s: String) -> String {
        String(key(s).filter { !$0.isWhitespace })
    }

    static func hasCyrillic(_ s: String) -> Bool {
        s.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
    }

    static func hasLatin(_ s: String) -> Bool {
        s.unicodeScalars.contains { ("a"..."z").contains($0) || ("A"..."Z").contains($0) }
    }

    private static let translit: [Character: String] = [
        "а": "a", "б": "b", "в": "v", "г": "g", "д": "d", "е": "e", "ё": "e", "ж": "zh", "з": "z",
        "и": "i", "й": "y", "к": "k", "л": "l", "м": "m", "н": "n", "о": "o", "п": "p", "р": "r",
        "с": "s", "т": "t", "у": "u", "ф": "f", "х": "h", "ц": "ts", "ч": "ch", "ш": "sh", "щ": "sch",
        "ъ": "", "ы": "y", "ь": "", "э": "e", "ю": "yu", "я": "ya",
    ]

    /// Lowercase Cyrillic → Latin (simple scheme); other characters pass through.
    static func transliterate(_ s: String) -> String {
        var out = ""
        for c in s { out += translit[c] ?? String(c) }
        return out
    }

    /// Optimal-string-alignment Damerau–Levenshtein distance.
    static func damerauLevenshtein(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var d = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { d[i][0] = i }
        for j in 0...b.count { d[0][j] = j }
        for i in 1...a.count {
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1)
                }
            }
        }
        return d[a.count][b.count]
    }
}

/// When a correction is committed. Never on a pause: only when the user presses Return/Enter
/// (`returnPressed`) or the edited span vanishes (message sent, field cleared). A candidate counts only
/// when the read that saw it started after the last key went down (`keyDown`): nothing was typed after
/// that read began, so it is not a half-typed word. All times are monotonic seconds; reads are fed with
/// their START time.
public struct CorrectionCommitTracker: Sendable {
    public enum Decision: Sendable, Equatable {
        case keepWatching
        /// Learn this pair now.
        case commit(CorrectionCandidate)
        /// Return came while the latest read predates the last key: start one more read at the given
        /// time (after Return) and feed it to `observe`; it decides.
        case readAgain(at: TimeInterval)
        /// Nothing more to learn from this dictation.
        case stop
    }

    /// How long a candidate must have stood still before a vanish (Send clicked) counts it as final.
    public let settle: TimeInterval
    /// How long after Return the confirming read starts.
    public let confirmDelay: TimeInterval
    /// A read must start at least this long after a key went down to reflect it (the app applies keys
    /// asynchronously).
    public let keyEcho: TimeInterval
    private var current: CorrectionCandidate?
    /// Start time of the first / latest read that saw `current`.
    private var since: TimeInterval = 0
    private var lastSeen: TimeInterval = 0
    private var lastKeyDown: TimeInterval = -.infinity
    /// Return time while waiting for a read started after it.
    private var confirmingSince: TimeInterval?
    private var finished = false

    public init(settle: TimeInterval = 0.3, confirmDelay: TimeInterval = 0.1, keyEcho: TimeInterval = 0.05) {
        self.settle = settle
        self.confirmDelay = confirmDelay
        self.keyEcho = keyEcho
    }

    /// A key other than Return went down at `time` (only the time is known — never which key).
    public mutating func keyDown(at time: TimeInterval) {
        lastKeyDown = max(lastKeyDown, time)
    }

    /// Nothing was typed after a read that started at `readStart` began.
    private func isFresh(_ readStart: TimeInterval) -> Bool { readStart >= lastKeyDown + keyEcho - 1e-9 }

    private var currentIsSettled: Bool { lastSeen - since >= settle - 1e-9 }

    public mutating func observe(_ observation: CorrectionObservation,
                                 readStartedAt time: TimeInterval) -> Decision {
        guard !finished else { return .stop }
        switch observation {
        case .candidate(let candidate):
            if candidate != current {
                current = candidate
                since = time
            }
            lastSeen = time
        case .unchanged, .noCandidate, .vanished:
            break
        }
        if let returnAt = confirmingSince {
            // A read already in flight when Return came does not decide.
            guard time >= returnAt else {
                if case .candidate = observation {} else { current = nil }
                return .readAgain(at: returnAt + confirmDelay)
            }
            confirmingSince = nil
            switch observation {
            case .candidate(let candidate):
                // The read after Return shows what was submitted: it wins — unless typing went on.
                if isFresh(time) { return finish(.commit(candidate)) }
                return .keepWatching
            case .unchanged, .noCandidate:
                current = nil
                // Return without a fix (a newline in an editor): the span is still there, keep watching.
                return .keepWatching
            case .vanished:
                return finish(.stop)
            }
        }
        switch observation {
        case .candidate:
            return .keepWatching
        case .unchanged, .noCandidate:
            current = nil
            return .keepWatching
        case .vanished:
            // Sent or cleared: only a candidate that stood still, with nothing typed since its read began.
            if let current, currentIsSettled, isFresh(lastSeen) { return finish(.commit(current)) }
            return finish(.stop)
        }
    }

    /// Return/Enter went down at `time` while watching.
    public mutating func returnPressed(at time: TimeInterval) -> Decision {
        guard !finished else { return .stop }
        if confirmingSince == nil, let current, isFresh(lastSeen) { return finish(.commit(current)) }
        confirmingSince = time
        return .readAgain(at: time + confirmDelay)
    }

    private mutating func finish(_ decision: Decision) -> Decision {
        finished = true
        return decision
    }
}
