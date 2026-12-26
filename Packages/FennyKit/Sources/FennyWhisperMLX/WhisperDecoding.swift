import Foundation
import MLX
import zlib

// Greedy / low-temperature decoding of one 30 s window, after mlx-whisper `decoding.py` (Apple, MIT):
// same initial-token layout (<|startofprev|> prompt, sot sequence, <|notimestamps|>), same logit
// filters (SuppressBlank on the first sampled token, SuppressTokens = non-speech symbols + control
// tokens), same no-speech probability, average log-probability and compression-ratio statistics.
// Everything here runs synchronously on the caller's thread; `WhisperRuntime` serializes access.

struct WhisperDecodeOptions {
    var language: String
    /// Text tokens placed after <|startofprev|>; the last 223 are kept (n_text_ctx / 2 - 1).
    var promptTokens: [Int] = []
    var temperature: Float = 0
    /// Max tokens to sample (mlx-whisper default: n_text_ctx / 2 = 224).
    var sampleLength: Int = 224
}

struct WhisperDecodeResult {
    var tokens: [Int]
    var text: String
    var avgLogprob: Float
    var noSpeechProb: Float
    var compressionRatio: Float
    var temperature: Float
    /// True when sampling stopped because the budget ran out, not on <|endoftext|>.
    var hitTokenBudget: Bool
}

/// gzip-style compression ratio of the text (zlib default level, like Python's `zlib.compress`).
/// Repetitive output compresses well; mlx-whisper treats > 2.4 as a failed decode.
func compressionRatio(of text: String) -> Float {
    let bytes = [UInt8](text.utf8)
    guard !bytes.isEmpty else { return 0 }
    var destinationLength = compressBound(uLong(bytes.count))
    var destination = [UInt8](repeating: 0, count: Int(destinationLength))
    let status = bytes.withUnsafeBufferPointer { src in
        destination.withUnsafeMutableBufferPointer { dst in
            compress2(dst.baseAddress, &destinationLength, src.baseAddress, uLong(bytes.count), Z_DEFAULT_COMPRESSION)
        }
    }
    guard status == Z_OK, destinationLength > 0 else { return 0 }
    return Float(bytes.count) / Float(destinationLength)
}

/// Stateless decoder helpers bound to one model + tokenizer. Not thread-safe (MLX arrays inside).
final class WhisperDecoder {
    let model: WhisperModel
    let tokenizer: WhisperTokenizer

    /// Additive masks over the vocabulary (float32, -inf where suppressed).
    private let suppressMask: MLXArray
    private let blankMask: MLXArray

    init(model: WhisperModel, tokenizer: WhisperTokenizer) {
        self.model = model
        self.tokenizer = tokenizer
        let n = model.dims.nVocab

        var suppress = Set(tokenizer.nonSpeechTokens)
        suppress.formUnion([tokenizer.transcribe, tokenizer.translate, tokenizer.sot, tokenizer.sotPrev, tokenizer.sotLM, tokenizer.noSpeech])
        self.suppressMask = Self.mask(size: n, indices: suppress.sorted())
        self.blankMask = Self.mask(size: n, indices: tokenizer.encode(" ") + [tokenizer.eot])
    }

    private static func mask(size: Int, indices: [Int]) -> MLXArray {
        var values = [Float](repeating: 0, count: size)
        for i in indices where i >= 0 && i < size { values[i] = -.infinity }
        return MLXArray(values)
    }

    // MARK: Encoder

    /// `mel`: `[nFrames, nMels]` float32 → audio features `[1, nAudioCtx, nAudioState]` (model dtype).
    func encode(mel: MLXArray) -> MLXArray {
        let dtype = model.encoder.conv1.weight.dtype
        let features = model.encoder(mel.asType(dtype).expandedDimensions(axis: 0))
        eval(features)
        return features
    }

    // MARK: Language detection

    /// One decoder step on `<|startoftranscript|>`; returns probabilities over `candidates`
    /// (all languages when empty), normalized over that set like `detect_language` does.
    func detectLanguage(features: MLXArray, candidates: [String] = []) -> [String: Float] {
        let tokens = candidates.isEmpty ? tokenizer.allLanguageTokens : candidates.compactMap { tokenizer.languageToken($0) }
        let cache = model.decoder.newCache()
        let hidden = model.decoder(MLXArray([Int32(tokenizer.sot)]).reshaped(1, 1), xa: features, cache: cache)
        let logits = model.decoder.logits(hidden[0, 0]).asType(.float32)
        let selected = logits[MLXArray(tokens.map { Int32($0) })]
        let probs = softmax(selected, axis: -1).asArray(Float.self)
        var result: [String: Float] = [:]
        for (token, p) in zip(tokens, probs) {
            if let code = tokenizer.languageCode(forToken: token) { result[code] = p }
        }
        return result
    }

    // MARK: Decoding

    /// `<|startofprev|> prompt[-223:] <|startoftranscript|><|lang|><|transcribe|><|notimestamps|>` and the index of sot.
    func initialTokens(_ options: WhisperDecodeOptions) -> (tokens: [Int], sotIndex: Int) {
        var initial: [Int] = []
        if !options.promptTokens.isEmpty {
            initial.append(tokenizer.sotPrev)
            initial.append(contentsOf: options.promptTokens.suffix(model.dims.nTextCtx / 2 - 1))
        }
        let sotIndex = initial.count
        initial.append(contentsOf: tokenizer.sotSequence(language: options.language, withoutTimestamps: true))
        return (initial, sotIndex)
    }

    /// Debug: raw (unfiltered, float32) logits of the first sampled position.
    func firstStepLogits(features: MLXArray, options: WhisperDecodeOptions) -> ([Int], MLXArray) {
        let (initial, _) = initialTokens(options)
        let cache = model.decoder.newCache()
        let prefix = MLXArray(initial.map { Int32($0) }).reshaped(1, initial.count)
        let hidden = model.decoder(prefix, xa: features, cache: cache)
        let logits = model.decoder.logits(hidden[0, initial.count - 1]).asType(.float32)
        eval(logits)
        return (initial, logits)
    }

    func decode(features: MLXArray, options: WhisperDecodeOptions) -> WhisperDecodeResult {
        let (initial, sotIndex) = initialTokens(options)
        let sampleBegin = initial.count
        let maxTotal = model.dims.nTextCtx
        let budget = min(options.sampleLength, maxTotal - sampleBegin)

        let cache = model.decoder.newCache()
        let eot = Int32(tokenizer.eot)

        // Prefill: hidden states for the whole prefix; project only sot (no-speech prob) and the last position.
        let prefix = MLXArray(initial.map { Int32($0) }).reshaped(1, initial.count)
        let hidden = model.decoder(prefix, xa: features, cache: cache)
        let picked = hidden[0][MLXArray([Int32(sotIndex), Int32(initial.count - 1)])]
        let logits = model.decoder.logits(picked).asType(.float32)  // [2, nVocab]
        let noSpeechProb = softmax(logits[0], axis: -1)[tokenizer.noSpeech]

        func sample(_ logits: MLXArray, first: Bool) -> (MLXArray, MLXArray) {
            var l = logits + suppressMask
            if first { l = l + blankMask }
            let next: MLXArray
            if options.temperature == 0 {
                next = l.argMax(axis: -1)
            } else {
                next = MLXRandom.categorical(l / options.temperature)
            }
            let logprobs = l - l.logSumExp(axis: -1, keepDims: true)
            return (next.asType(.int32), logprobs[next])
        }

        var (pending, stepLogprob) = sample(logits[1], first: true)
        var sumLogprob = stepLogprob
        asyncEval(pending, sumLogprob, noSpeechProb)

        var tokens: [Int] = []
        var hitBudget = false
        var step = 1
        while true {
            // Quitting: stop at the next token (the result is never used); `MLXShutdown` waits for this body.
            if GPUWorkGate.shared.isClosing { break }
            if step >= budget {
                // Budget exhausted: the pending token is the last one we may take.
                let t = pending.item(Int32.self)
                if t != eot { tokens.append(Int(t)); hitBudget = true }
                break
            }
            // Queue the next step before reading the pending token so the GPU never idles (as in
            // mlx-whisper's `_main_loop`). The cache gets one extra entry if this turns out to be EOT.
            let h = model.decoder(pending.reshaped(1, 1), xa: features, cache: cache)
            let l = model.decoder.logits(h[0, 0]).asType(.float32)
            let (next, lp) = sample(l, first: false)
            let nextSum = sumLogprob + lp
            asyncEval(next, nextSum)

            let t = pending.item(Int32.self)
            if t == eot { break }
            tokens.append(Int(t))
            pending = next
            sumLogprob = nextSum
            step += 1
        }

        // sum_logprobs includes the EOT step; avg divides by len(tokens) + 1 like mlx-whisper.
        let total = sumLogprob.item(Float.self)
        let text = tokenizer.decode(tokens).trimmingCharacters(in: .whitespaces)
        return WhisperDecodeResult(
            tokens: tokens,
            text: text,
            avgLogprob: total / Float(tokens.count + 1),
            noSpeechProb: noSpeechProb.item(Float.self),
            compressionRatio: compressionRatio(of: text),
            temperature: options.temperature,
            hitTokenBudget: hitBudget)
    }
}
