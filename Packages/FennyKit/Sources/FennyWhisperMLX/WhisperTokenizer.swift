import Foundation

// Whisper's multilingual tokenizer: tiktoken-style byte-level BPE (`multilingual.tiktoken`, shipped as a
// resource; the file is the OpenAI Whisper asset, MIT) plus the special tokens laid out exactly like
// openai/whisper and mlx-whisper (`tokenizer.py`): <|endoftext|>, <|startoftranscript|>, one token per
// language, <|translate|>, <|transcribe|>, <|startoflm|>, <|startofprev|>, <|nospeech|>, <|notimestamps|>,
// then 1501 timestamp tokens.

public enum WhisperTokenizerError: LocalizedError {
    case missingResource(String)
    case malformedVocabulary(String)

    public var errorDescription: String? {
        switch self {
        case .missingResource(let name): "Ресурс токенизатора не найден: \(name)"
        case .malformedVocabulary(let why): "Повреждён словарь токенизатора: \(why)"
        }
    }
}

public final class WhisperTokenizer: @unchecked Sendable {
    /// Whisper language codes in token order (`<|en|>` is `sot + 1`, `<|zh|>` is `sot + 2`, ...).
    public static let languageCodes: [String] = [
        "en", "zh", "de", "es", "ru", "ko", "fr", "ja", "pt", "tr", "pl", "ca", "nl", "ar", "sv", "it", "id", "hi",
        "fi", "vi", "he", "uk", "el", "ms", "cs", "ro", "da", "hu", "ta", "no", "th", "ur", "hr", "bg", "lt", "la",
        "mi", "ml", "cy", "sk", "te", "fa", "lv", "bn", "sr", "az", "sl", "kn", "et", "mk", "br", "eu", "is", "hy",
        "ne", "mn", "bs", "kk", "sq", "sw", "gl", "mr", "pa", "si", "km", "sn", "yo", "so", "af", "oc", "ka", "be",
        "tg", "sd", "gu", "am", "yi", "lo", "uz", "fo", "ht", "ps", "tk", "nn", "mt", "sa", "lb", "my", "bo", "tl",
        "mg", "as", "tt", "haw", "ln", "ha", "ba", "jw", "su", "yue",
    ]

    /// tiktoken's GPT-2 style pre-tokenizer (Whisper uses the case-sensitive variant).
    private static let pattern = #"'s|'t|'re|'ve|'m|'ll|'d| ?\p{L}+| ?\p{N}+| ?[^\s\p{L}\p{N}]+|\s+(?!\S)|\s+"#

    private let ranks: [[UInt8]: Int]
    private let bytesByID: [[UInt8]]
    private let regex: NSRegularExpression
    private let specialByName: [String: Int]
    private let specialByID: [Int: String]
    private let cacheLock = NSLock()
    private var bpeCache: [[UInt8]: [Int]] = [:]

    public let numLanguages: Int
    /// Number of plain BPE tokens (50257 for Whisper).
    public let baseVocabularySize: Int
    public let eot: Int
    public let sot: Int
    public let translate: Int
    public let transcribe: Int
    public let sotLM: Int
    public let sotPrev: Int
    public let noSpeech: Int
    public let noTimestamps: Int
    public let timestampBegin: Int
    /// Total vocabulary including special and timestamp tokens.
    public let vocabularySize: Int
    /// Tokens Whisper suppresses to avoid non-speech annotations (♪, [, (, etc.). Mirrors
    /// `Tokenizer.non_speech_tokens` in mlx-whisper.
    public let nonSpeechTokens: [Int]

    /// Loads the bundled `multilingual.tiktoken`. `numLanguages` is 99 for large-v2 and earlier, 100 for v3.
    public static func multilingual(numLanguages: Int = 100) throws -> WhisperTokenizer {
        guard let url = Bundle.module.url(forResource: "multilingual", withExtension: "tiktoken") else {
            throw WhisperTokenizerError.missingResource("multilingual.tiktoken")
        }
        return try WhisperTokenizer(ranksFile: url, numLanguages: numLanguages)
    }

    public init(ranksFile: URL, numLanguages: Int) throws {
        let text = try String(contentsOf: ranksFile, encoding: .utf8)
        var ranks: [[UInt8]: Int] = [:]
        var byID: [[UInt8]] = []
        ranks.reserveCapacity(51_000)
        byID.reserveCapacity(51_000)
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let parts = line.split(separator: " ")
            // Rank 50256 is the empty byte string, written as a bare "=" (Python's b64decode accepts it).
            let b64 = String(parts.first ?? "")
            let decoded = Data(base64Encoded: b64) ?? (b64.allSatisfy { $0 == "=" } ? Data() : nil)
            guard parts.count == 2, let data = decoded, let rank = Int(parts[1]) else {
                throw WhisperTokenizerError.malformedVocabulary("line '\(line.prefix(40))'")
            }
            guard rank == byID.count else {
                throw WhisperTokenizerError.malformedVocabulary("ranks are not consecutive at \(rank)")
            }
            let bytes = [UInt8](data)
            ranks[bytes] = rank
            byID.append(bytes)
        }
        let regex = try NSRegularExpression(pattern: Self.pattern, options: [])
        self.ranks = ranks
        self.bytesByID = byID
        self.baseVocabularySize = byID.count
        self.regex = regex
        self.numLanguages = numLanguages

        var specials: [String] = ["<|endoftext|>", "<|startoftranscript|>"]
        specials += Self.languageCodes.prefix(numLanguages).map { "<|\($0)|>" }
        specials += ["<|translate|>", "<|transcribe|>", "<|startoflm|>", "<|startofprev|>", "<|nospeech|>", "<|notimestamps|>"]
        specials += (0...1500).map { String(format: "<|%.2f|>", Double($0) * 0.02) }
        var byName: [String: Int] = [:]
        var byIDMap: [Int: String] = [:]
        var next = byID.count
        for name in specials {
            byName[name] = next
            byIDMap[next] = name
            next += 1
        }
        self.specialByName = byName
        self.specialByID = byIDMap
        self.vocabularySize = next

        self.eot = byName["<|endoftext|>"]!
        self.sot = byName["<|startoftranscript|>"]!
        self.translate = byName["<|translate|>"]!
        self.transcribe = byName["<|transcribe|>"]!
        self.sotLM = byName["<|startoflm|>"]!
        self.sotPrev = byName["<|startofprev|>"]!
        self.noSpeech = byName["<|nospeech|>"]!
        self.noTimestamps = byName["<|notimestamps|>"]!
        self.timestampBegin = byName["<|0.00|>"]!

        // non_speech_tokens: symbols that may wrap speaker tags / annotations; hyphen and apostrophe are
        // only suppressed at word start. Uses the static encoder because `self` is not complete yet.
        let enc: (String) -> [Int] = { Self.encode($0, regex: regex, ranks: ranks) }
        var symbols = Array("\"#()*+/:;<=>@[\\]^_`{|}~「」『』").map(String.init)
        symbols += "<< >> <<< >>> -- --- -( -[ (' (\" (( )) ((( ))) [[ ]] {{ }} ♪♪ ♪♪♪".split(separator: " ").map(String.init)
        let miscellaneous = Set("♩♪♫♬♭♮♯".map(String.init))
        var result = Set<Int>()
        result.insert(enc(" -")[0])
        result.insert(enc(" '")[0])
        for symbol in symbols + miscellaneous.sorted() {
            for tokens in [enc(symbol), enc(" " + symbol)] {
                if tokens.count == 1 || miscellaneous.contains(symbol) {
                    result.insert(tokens[0])
                }
            }
        }
        self.nonSpeechTokens = result.sorted()
    }

    // MARK: Special tokens

    public func specialToken(_ name: String) -> Int? { specialByName[name] }

    public func languageToken(_ code: String) -> Int? {
        guard let index = Self.languageCodes.prefix(numLanguages).firstIndex(of: code.lowercased()) else { return nil }
        return sot + 1 + index
    }

    public func languageCode(forToken token: Int) -> String? {
        let index = token - sot - 1
        guard index >= 0, index < numLanguages else { return nil }
        return Self.languageCodes[index]
    }

    public var allLanguageTokens: [Int] { (0..<numLanguages).map { sot + 1 + $0 } }

    /// `<|startoftranscript|><|lang|><|transcribe|>[<|notimestamps|>]`.
    public func sotSequence(language: String, withoutTimestamps: Bool = true) -> [Int] {
        var seq = [sot]
        if let lang = languageToken(language) { seq.append(lang) }
        seq.append(transcribe)
        if withoutTimestamps { seq.append(noTimestamps) }
        return seq
    }

    // MARK: Encode / decode

    /// Byte-level BPE encoding of plain text (special tokens are never produced from text).
    public func encode(_ text: String) -> [Int] {
        let ns = text as NSString
        var out: [Int] = []
        for match in regex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length)) {
            let piece = Array(ns.substring(with: match.range).utf8)
            if let whole = ranks[piece] {
                out.append(whole)
            } else if let cached = cacheLock.withLock({ bpeCache[piece] }) {
                out.append(contentsOf: cached)
            } else {
                let ids = Self.bpe(piece, ranks: ranks)
                cacheLock.withLock { if bpeCache.count < 20_000 { bpeCache[piece] = ids } }
                out.append(contentsOf: ids)
            }
        }
        return out
    }

    /// Text of the given tokens; special and timestamp tokens are dropped (like mlx-whisper's `decode`).
    public func decode(_ tokens: [Int]) -> String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(tokens.count * 4)
        for t in tokens where t >= 0 && t < baseVocabularySize {
            bytes.append(contentsOf: bytesByID[t])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Debug rendering including special tokens as `<|...|>`.
    public func decodeWithSpecials(_ tokens: [Int]) -> String {
        var out = ""
        var run: [Int] = []
        for t in tokens {
            if t < baseVocabularySize {
                run.append(t)
            } else {
                out += decode(run)
                run = []
                out += specialByID[t] ?? "<|\(t)|>"
            }
        }
        return out + decode(run)
    }

    private static func encode(_ text: String, regex: NSRegularExpression, ranks: [[UInt8]: Int]) -> [Int] {
        let ns = text as NSString
        var out: [Int] = []
        for match in regex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length)) {
            out.append(contentsOf: bpe(Array(ns.substring(with: match.range).utf8), ranks: ranks))
        }
        return out
    }

    /// Standard tiktoken merge: repeatedly join the adjacent pair with the lowest rank.
    private static func bpe(_ piece: [UInt8], ranks: [[UInt8]: Int]) -> [Int] {
        if let whole = ranks[piece] { return [whole] }
        var parts: [[UInt8]] = piece.map { [$0] }
        while parts.count > 1 {
            var bestRank = Int.max
            var bestIndex = -1
            for i in 0..<(parts.count - 1) {
                if let rank = ranks[parts[i] + parts[i + 1]], rank < bestRank {
                    bestRank = rank
                    bestIndex = i
                }
            }
            if bestIndex < 0 { break }
            parts[bestIndex] += parts[bestIndex + 1]
            parts.remove(at: bestIndex + 1)
        }
        // Every single byte is in the vocabulary, so each part resolves.
        return parts.map { ranks[$0]! }
    }
}
