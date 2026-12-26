import Foundation
import FennyCore

/// Turns the user dictionary into Whisper "previous text" prompt tokens. The framing is
/// one Russian sentence, then the terms. A bare
/// English list made Whisper translate Russian clips (our benchmark), so English framing is used only when
/// Russian is not in play; other languages get a short framing in their own language.
enum WhisperPrompt {
    /// Trimmed, non-empty, de-duplicated (case-insensitive) terms in their original order.
    static func selectTerms(_ vocabulary: [String]) -> [String] {
        var seen = Set<String>()
        return vocabulary
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    static let coreGlossaryTerms: [String] = [
        "GitHub", "TypeScript", "Swift", "SwiftUI", "Xcode", "Python", "React", "Next.js", "Node.js",
        "Docker", "Kubernetes", "PostgreSQL", "Redis", "npm", "git", "README", "ESLint", "useEffect",
        "package.json", "Claude Code", "Slack", "Jira", "Grafana", "Markdown", "YAML",
    ]

    /// User's own entries first (anything not in the built-in glossary), then core glossary terms, then the rest.
    static func prioritize(_ vocabulary: [String]) -> [String] {
        let glossary = Set(Vocabulary.defaultDeveloperGlossary.terms.map { $0.lowercased() })
        let terms = selectTerms(vocabulary)
        let present = Set(terms.map { $0.lowercased() })
        let user = terms.filter { !glossary.contains($0.lowercased()) }
        let core = coreGlossaryTerms.filter { present.contains($0.lowercased()) }
        let picked = Set((user + core).map { $0.lowercased() })
        let rest = terms.filter { !picked.contains($0.lowercased()) }
        return user + core + rest
    }

    /// The language the prompt sentence is framed in: the forced one; with several candidates, Russian
    /// when it is among them (an English-framed prompt made Whisper translate Russian clips), otherwise
    /// the first non-English one (English terms inside Spanish speech, say), otherwise English.
    static func framingLanguage(requested: String?, candidates: [String]) -> String {
        if let requested { return requested }
        if candidates.contains("ru") { return "ru" }
        return candidates.first { $0 != "en" } ?? "en"
    }

    /// Framing for a window decoded in `language` while detecting among `candidates`: its own language,
    /// except English with Russian in play — an English-framed prompt made Whisper translate Russian
    /// (a Russian window misdetected as English must not be pushed further towards English).
    static func framingLanguage(decoding language: String, candidates: [String]) -> String {
        language == "en" && candidates.contains("ru") ? "ru" : language
    }

    static func sentence(terms: [String], language: String?) -> String {
        let list = terms.joined(separator: ", ")
        switch language {
        case "en": return " Terms: \(list)."
        case "es": return " Términos: \(list)."
        case "de": return " Begriffe: \(list)."
        case "fr": return " Termes : \(list)."
        case "pt": return " Termos: \(list)."
        default: return " Разработчик диктует задачи. Термины: \(list)."
        }
    }

    /// Prompt tokens for as many terms as fit in `maxTokens`; nil when nothing fits. Encoding is
    /// incremental on the sentence (BPE is context dependent), so the result is exactly
    /// `encode(" " + prompt.strip())` like mlx-whisper's `initial_prompt` handling.
    static func tokens(for vocabulary: [String], language: String?, maxTokens: Int, encode: (String) -> [Int]) -> [Int]? {
        let terms = selectTerms(vocabulary)
        guard !terms.isEmpty, maxTokens > 0 else { return nil }
        var chosen: [String] = []
        var result: [Int] = []
        for term in terms {
            let candidate = encode(sentence(terms: chosen + [term], language: language))
            if candidate.count > maxTokens { break }
            chosen.append(term)
            result = candidate
        }
        return result.isEmpty ? nil : result
    }
}

/// Drops the stock phrases Whisper emits on silence or noise and collapses trailing repetition loops.
///
/// Three kinds of stock phrase:
/// - **credits** — subtitle credits nobody dictates («Субтитры сделал DimaTorzok»): dropped on text alone,
///   as the whole output, a trailing sentence or glued to the end;
/// - **outros** — YouTube-style closings («Продолжение следует», «Спасибо за просмотр»): dropped as a
///   trailing sentence after real speech; as the whole output only when the audio has no voice;
/// - **ordinary** — words people really say («Спасибо», «Пока», «Конец», «Thank you», «Музыка»):
///   dropped only as the whole output of audio with no voice (`hasVoice`), never at the end of speech.
public enum WhisperOutputFilter {
    enum Kind: String { case credit, outro, ordinary }

    static let creditPrefixes: [String] = [
        "субтитры сделал", "субтитры создал", "субтитры создавал", "субтитры подготовил", "субтитры и перевод",
        "редактор субтитров", "корректор а.", "перевод субтитров", "перевод и субтитры",
        "subtitles by", "subtitles created by", "subtitles made by", "captions by", "amara.org",
    ]
    static let outroPrefixes: [String] = [
        "продолжение следует", "спасибо за просмотр", "спасибо что посмотрели", "благодарю за просмотр",
        "подписывайтесь на канал", "подписывайтесь на наш канал", "подпишитесь на канал", "ставьте лайк",
        "увидимся в следующем видео",
        "thank you for watching", "thanks for watching", "thank you so much for watching", "thank you very much for watching",
        "please subscribe", "don't forget to subscribe", "like and subscribe", "see you in the next video",
    ]
    static let ordinaryPrefixes: [String] = [
        "спасибо за внимание", "до новых встреч", "до скорых встреч", "всем пока", "озвучка", "озвучено", "переведено",
        // Any other «Субтитры …» line («Субтитры Zanis,» on 30 s of rumble), but also «Субтитры по умолчанию выключены».
        "субтитры", "transcribed by", "translated by", "see you next time", "www.",
        // es / de / fr / pt: a leftover credit start after a glued credit was cut, and closings people also say.
    ]

    // es / de / fr / pt (added with «Мои языки»). Matched as whole words (`startsWith`), unlike the ru/en lists
    // above, whose stem matching («подписывайтесь на канал…», «спасибо за просмотры») stays as it was.
    /// Credits nobody dictates: dropped on text alone (prefix + anything).
    static let creditPrefixesMore: [String] = [
        "subtítulos realizados por", "subtítulos por la comunidad", "subtitulado por",
        "untertitel im auftrag des", "untertitel der amara.org", "untertitelung des", "untertitelung aufgrund der",
        "sous titres réalisés par", "sous titres réalisés para", "sous titres par", "sous titrage st",
        "sous titrage société radio canada",
        "legendas pela comunidade", "legendado por",
    ]
    /// Closings: only the bare phrase («¡Gracias por ver!»); with more words («Gracias por ver el informe») it is speech.
    static let outroPhrasesMore: [String] = [
        "gracias por ver", "gracias por vernos", "nos vemos en el próximo video",
        "danke fürs zuschauen", "vielen dank fürs zuschauen", "abonniert den kanal",
        "merci d avoir regardé", "merci de nous avoir regardés", "à bientôt pour une nouvelle vidéo",
        "obrigado por assistir", "obrigada por assistir", "inscreva se no canal", "até o próximo vídeo",
    ]
    /// Ordinary: dropped only as the whole output of audio without a voice.
    static let ordinaryPrefixesMore: [String] = [
        "subtítulos", "untertitel", "untertitelung", "sous titres", "sous titrage", "legendas",
        "suscríbete", "abonnez vous", "bis zum nächsten mal",
    ]
    static let creditExact: Set<String> = ["", "субтитры", "subtitles", "редактор субтитров"]
    static let ordinaryExact: Set<String> = [
        "музыка", "music", "аплодисменты", "applause", "смех", "laughter", "тишина",
        "thank you", "thanks", "bye", "bye bye", "спасибо", "пока", "пока пока", "you",
        "конец", "the end", "мм", "ммм", "хм", "эм", "эээ", "корректор",
        "música", "musik", "musique", "gracias", "danke", "merci", "obrigado", "obrigada",
        "subtítulos", "untertitel", "sous titres", "legendas",
    ]
    /// Single words Whisper tacks onto the end of a window on a pause ("…и прочие вещи Субтитры").
    /// (Not the es/de/pt words: German nouns are capitalised mid-sentence — «…die Untertitel.».)
    static let trailingWords: Set<String> = ["субтитры", "subtitles"]
    static let loopThreshold = 3
    static let maxPrefixWords = 8

    static func normalize(_ s: String) -> String {
        var out = ""
        var lastWasSpace = true
        for ch in s.lowercased() {
            if ch.isLetter || ch.isNumber || ch == "." {
                out.append(ch)
                lastWasSpace = false
            } else if !lastWasSpace {
                out.append(" ")
                lastWasSpace = true
            }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    /// True when `fragment` is a stock phrase of any kind (what a recording with no voice is dropped for).
    public static func isHallucination(_ fragment: String) -> Bool {
        hallucinationRule(fragment) != nil
    }

    /// Which rule calls `fragment` a stock phrase ("noLetters", "exact" or "prefix") and of which kind;
    /// nil when it is not one. Text without letters counts as a credit (there is nothing to keep).
    static func hallucinationRule(_ fragment: String) -> (rule: String, kind: Kind)? {
        let n = normalize(fragment)
        guard n.contains(where: { $0.isLetter || $0.isNumber }) else { return ("noLetters", .credit) }
        // normalize keeps "." (for "www."), so also compare without trailing dots: "Субтитры." / "Спасибо."
        let bare = n.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        if creditExact.contains(n) || creditExact.contains(bare) { return ("exact", .credit) }
        if ordinaryExact.contains(n) || ordinaryExact.contains(bare) { return ("exact", .ordinary) }
        guard n.split(separator: " ").count <= maxPrefixWords else { return nil }
        if creditPrefixes.contains(where: { n.hasPrefix($0) }) || creditPrefixesMore.contains(where: { startsWith(n, $0) }) {
            return ("prefix", .credit)
        }
        if outroPrefixes.contains(where: { n.hasPrefix($0) }) || outroPhrasesMore.contains(where: { isPhrase(n, $0) }) {
            return ("prefix", .outro)
        }
        if ordinaryPrefixes.contains(where: { n.hasPrefix($0) }) || ordinaryPrefixesMore.contains(where: { startsWith(n, $0) }) {
            return ("prefix", .ordinary)
        }
        return nil
    }

    /// `n` is exactly the phrase, give or take punctuation («¡Gracias por ver!»), not a longer sentence.
    static func isPhrase(_ n: String, _ phrase: String) -> Bool {
        guard startsWith(n, phrase) else { return false }
        return !n.dropFirst(phrase.count).contains { $0.isLetter || $0.isNumber }
    }

    /// `n` starts with the stock phrase as whole words: "gracias por ver" matches «Gracias por ver.» but not
    /// «Gracias por verificarlo». A phrase ending in a non-letter ("www.", "корректор а.") matches as is.
    static func startsWith(_ n: String, _ phrase: String) -> Bool {
        guard n.hasPrefix(phrase) else { return false }
        guard let last = phrase.last, last.isLetter || last.isNumber else { return true }
        let rest = n.dropFirst(phrase.count)
        guard let next = rest.first else { return true }
        return !(next.isLetter || next.isNumber)
    }

    /// Drops a hallucinated last word such as "Субтитры" (with trailing punctuation) when real text precedes it.
    static func stripTrailingWord(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
        guard let space = trimmed.lastIndex(where: { $0.isWhitespace }) else { return text }
        let lastWord = trimmed[trimmed.index(after: space)...]
        // Whisper's version is capitalized mid-sentence; a spoken "включи субтитры" stays lowercase.
        guard trailingWords.contains(lastWord.lowercased()), lastWord.first?.isUppercase == true else { return text }
        let before = trimmed[..<space].trimmingCharacters(in: .whitespaces)
        guard let prev = before.last, !".!?…".contains(prev) else { return text }
        return String(trimmed[..<space]).trimmingCharacters(in: .whitespaces)
    }

    /// Subtitle credits Whisper glues onto the end of real speech without a sentence break
    /// ("…эту сборку ещё раз Субтитры создавал DimaTorzok."). Only phrases nobody dictates mid-sentence.
    static let gluedCredits: [String] = [
        "субтитры сделал", "субтитры создал", "субтитры создавал", "субтитры подготовил", "субтитры от",
        "субтитры и перевод", "редактор субтитров", "корректор а", "перевод субтитров",
        "subtitles by", "subtitles created by", "subtitles made by", "amara.org",
        // Outros: cut only when capitalized mid-sentence (Whisper's form), never a spoken lowercase one.
        "продолжение следует", "спасибо за просмотр", "подписывайтесь на канал", "подписывайтесь на наш канал",
        "ставьте лайк", "thank you for watching", "thanks for watching", "please subscribe",
    ]

    /// Cuts a subtitle credit glued to the end of the text: it starts with a capitalized word (Whisper's
    /// credit is capitalized even mid-sentence) and runs to the end in at most `maxPrefixWords` words.
    /// The credit name "DimaTorzok" is cut whatever the case.
    static func stripGluedCredit(_ text: String) -> String {
        let words = text.split(whereSeparator: { $0.isWhitespace })
        guard words.count >= 2 else { return text }
        let first = max(1, words.count - maxPrefixWords)
        for i in first..<words.count {
            let tail = normalize(words[i...].joined(separator: " "))
            // After a sentence break the trailing-sentence rule handles it (and logs it as such).
            if let prev = words[i - 1].last, ".!?…".contains(prev) { continue }
            let capitalized = words[i].first?.isUppercase == true
            let glued = gluedCredits.contains { tail.hasPrefix($0) } || creditPrefixesMore.contains { startsWith(tail, $0) }
            let credit = (capitalized && glued) || (glued && tail.contains("dimatorzok"))
            guard credit else { continue }
            let cut = text[..<words[i].startIndex]
            return cut.trimmingCharacters(in: CharacterSet(charactersIn: ",;:—–-").union(.whitespacesAndNewlines))
        }
        return text
    }

    /// Strips hallucinated trailing sentences and collapses a repeated trailing phrase.
    /// `hasVoice` answers whether the audio behind the text holds a voice (`VoicingDetector`); it is asked
    /// only when the whole output is an outro or ordinary stock phrase. nil (unknown) keeps such text.
    public static func clean(_ text: String, hasVoice: (() -> Bool)? = nil) -> String {
        cleanDetailed(text, hasVoice: hasVoice).text
    }

    /// `clean`, plus the rules that changed the text, for the log (never the text itself):
    /// "filter.loop", "filter.trailingWord", "filter.all.<rule>" (a credit: everything dropped),
    /// "filter.all.<rule>.noVoice" (a stock phrase on audio without a voice: everything dropped),
    /// "filter.keptVoiced" / "filter.keptUnknown" (a stock phrase kept: there is a voice / no audio check),
    /// "filter.trailingSentence.<rule>".
    public static func cleanDetailed(_ input: String, hasVoice: (() -> Bool)? = nil) -> (text: String, rules: [String]) {
        var rules: [String] = []
        let uncaptioned = stripSoundCaptions(input)
        if uncaptioned != input { rules.append("filter.soundCaption") }
        let trimmed = uncaptioned.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty, !rules.isEmpty { return ("", rules) }
        let collapsed = collapseTrailingLoop(trimmed)
        if collapsed != trimmed { rules.append("filter.loop") }
        // A whole-output credit goes before anything is cut from its end (cutting a glued «Amara.org» first
        // left «Untertitel der»).
        if let (rule, kind) = hallucinationRule(collapsed), kind == .credit {
            rules.append("filter.all.\(rule)")
            return ("", rules)
        }
        let unglued = stripGluedCredit(collapsed)
        if unglued != collapsed { rules.append("filter.gluedCredit") }
        let stripped = stripTrailingWord(unglued)
        if stripped != unglued { rules.append("filter.trailingWord") }
        let boundary: Set<Character> = [".", "!", "?", "…"]
        var text = stripped
        while !text.isEmpty {
            if let (rule, kind) = hallucinationRule(text) {
                if kind == .credit {
                    rules.append("filter.all.\(rule)")
                    return ("", rules)
                }
                // Said aloud or invented on silence? Only the audio can tell.
                guard let hasVoice else {
                    rules.append("filter.keptUnknown")
                    break
                }
                if hasVoice() {
                    rules.append("filter.keptVoiced")
                    break
                }
                rules.append("filter.all.\(rule).noVoice")
                return ("", rules)
            }
            var end = text.endIndex
            while end > text.startIndex {
                let prev = text.index(before: end)
                guard boundary.contains(text[prev]) || text[prev].isWhitespace else { break }
                end = prev
            }
            let body = text[text.startIndex..<end]
            guard let cut = body.lastIndex(where: { boundary.contains($0) }) else { break }
            let tail = body[body.index(after: cut)...]
            // An ordinary closing («…до пятницы. Спасибо.») is the user's; only credits and outros go.
            guard let (rule, kind) = hallucinationRule(String(tail)), kind != .ordinary else { break }
            rules.append("filter.trailingSentence.\(rule)")
            text = String(body[...cut]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (text, rules)
    }

    /// Joins the texts of a long recording's windows. Every window but the last goes through `cleanDetailed`
    /// first: Whisper ends a window with a credit as readily as the whole recording, and once joined it sits
    /// mid-text where the end-of-text rules can't see it. No voice check per window
    /// (nil: a whole-window outro or ordinary phrase stays); the last window is left to the caller's
    /// whole-output pass. Rules come back as "filter.window<N>.<rule>" (1-based), only those that cut text.
    public static func joinWindows(_ texts: [String]) -> (text: String, rules: [String]) {
        var kept: [String] = []
        var rules: [String] = []
        for (index, text) in texts.enumerated() {
            guard index < texts.count - 1 else {
                kept.append(text)
                break
            }
            let cleaned = cleanDetailed(text)
            rules += cleaned.rules
                .filter { !$0.hasPrefix("filter.kept") }
                .map { "filter.window\(index + 1)." + $0.dropFirst("filter.".count) }
            kept.append(cleaned.text)
        }
        let text = kept.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return (text, rules)
    }

    // MARK: Sound captions («ДИНАМИЧНАЯ МУЗЫКА» in dictations, mostly over pauses)

    /// The nouns of the sound captions Whisper learnt from subtitles («ДИНАМИЧНАЯ МУЗЫКА», «[Смех]», «[MUSIC]»).
    static let captionNouns: Set<String> = [
        "музыка", "музыки", "смех", "аплодисменты", "шум", "тишина", "вздох", "вздыхает", "кашель", "кашляет",
        "звонок", "стук", "смеётся", "смеется", "плачет", "поёт", "поет", "песня", "мелодия",
        "music", "laughter", "laughs", "laughing", "applause", "silence", "noise", "sighs", "coughs", "inaudible",
        "música", "musik", "musique", "risas", "rires", "aplausos", "applaus", "applaudissements", "lachen",
    ]

    /// Drops sound captions anywhere in the text: a run of all-capital words (each of 2+ letters) holding a
    /// caption noun — dictated speech never comes out in capitals, acronyms («API», «ООО») hold no such noun —
    /// and a short bracketed caption in any case («[музыка]», «(Смех)»).
    static func stripSoundCaptions(_ text: String) -> String {
        let tokens = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !tokens.isEmpty else { return text }
        func letters(_ t: String) -> String { String(t.filter { $0.isLetter }) }
        func isCaps(_ t: String) -> Bool {
            let l = letters(t)
            return l.count >= 2 && l.allSatisfy { $0.isUppercase }
        }
        func isNoun(_ t: String) -> Bool { captionNouns.contains(letters(t).lowercased()) }
        var drop = [Bool](repeating: false, count: tokens.count)
        // Runs of capital words.
        var i = 0
        while i < tokens.count {
            guard isCaps(tokens[i]) else { i += 1; continue }
            var j = i
            while j + 1 < tokens.count, isCaps(tokens[j + 1]) { j += 1 }
            if tokens[i...j].contains(where: isNoun) { for k in i...j { drop[k] = true } }
            i = j + 1
        }
        // Bracketed captions of up to 4 words.
        i = 0
        while i < tokens.count {
            guard let open = tokens[i].first, open == "[" || open == "(" else { i += 1; continue }
            let close: Character = open == "[" ? "]" : ")"
            var j = i
            while j < tokens.count, j - i < 4, !tokens[j].contains(close) { j += 1 }
            if j < tokens.count, tokens[j].contains(close), tokens[i...j].contains(where: isNoun) {
                for k in i...j { drop[k] = true }
                i = j + 1
            } else {
                i += 1
            }
        }
        guard drop.contains(true) else { return text }
        let ends: Set<Character> = [".", "!", "?", "…"]
        var kept: [String] = []
        for (index, token) in tokens.enumerated() {
            if !drop[index] { kept.append(token); continue }
            // A caption ending the text took the speech's full stop with it («…отчёт ДИНАМИЧНАЯ МУЗЫКА.»): keep it.
            guard index == tokens.count - 1,
                  let end = token.trimmingCharacters(in: CharacterSet(charactersIn: "])")).last, ends.contains(end),
                  let last = kept.last, let lastChar = last.last, !ends.contains(lastChar) else { continue }
            kept[kept.count - 1] = last.trimmingCharacters(in: CharacterSet(charactersIn: ",;:—–-")) + String(end)
        }
        return kept.joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ",;:—–-").union(.whitespacesAndNewlines))
    }

    /// If the text ends with the same 1–6 word phrase repeated `loopThreshold`+ times, keep one copy.
    static func collapseTrailingLoop(_ text: String) -> String {
        let words = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard words.count >= loopThreshold else { return text }
        let keys = words.map(normalize)
        for n in 1...min(6, words.count / loopThreshold) {
            let unit = Array(keys[(keys.count - n)...])
            var reps = 1
            while (reps + 1) * n <= keys.count,
                  Array(keys[(keys.count - (reps + 1) * n)..<(keys.count - reps * n)]) == unit {
                reps += 1
            }
            if reps >= loopThreshold {
                return words[..<(words.count - (reps - 1) * n)].joined(separator: " ")
            }
        }
        return text
    }
}
