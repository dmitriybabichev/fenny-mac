import Foundation
import MLX
import FennyCore

public enum MLXWhisperError: LocalizedError, Sendable {
    case notPrepared
    case unloaded

    public var errorDescription: String? {
        switch self {
        case .notPrepared: "Модель распознавания не загружена."
        case .unloaded: "Модель выгружена."
        }
    }
}

/// Whisper (MLX Swift, fp16 on the GPU) implementation of `Transcriber`, tuned for short RU/EN dictation.
/// Decoding follows mlx-whisper: greedy, no timestamps, `<|startofprev|>` vocabulary prompt, one
/// temperature-0.2 retry when the output is repetitive, no-speech gate.
public actor MLXWhisperTranscriber: Transcriber, IncrementalTranscribing {
    public struct Options: Sendable {
        /// Hugging Face id of an mlx-community Whisper checkpoint (see `MLXWhisperModelManager.catalog`).
        public var modelID: String = MLXWhisperModelManager.defaultModelID
        /// Load from this directory instead of the model manager (development / benchmarks).
        public var modelDirectory: URL? = nil
        /// Prepend the user dictionary as a Whisper prompt to bias spelling of terms.
        public var useVocabularyPrompt: Bool = true
        /// Prompt token cap. Whisper keeps the last n_text_ctx/2 - 1 = 223 prompt tokens; MLX prefills
        /// them in one batched pass, so long prompts are nearly free (bench: 180 tokens ≈ +0 ms).
        public var maxPromptTokens: Int = 223
        /// User terms first, then a curated core of the built-in glossary, then the rest.
        public var prioritizePromptTerms: Bool = true
        /// Raw prompt text used instead of the vocabulary prompt (benchmarks / debugging). Encoded as
        /// `" " + text.strip()` and truncated to the last 223 tokens exactly like mlx-whisper's `initial_prompt`.
        public var customPrompt: String? = nil
        /// Re-decode once at temperature 0.2 when the greedy output is repetitive (compression ratio
        /// above `compressionRatioThreshold` or the token budget ran out). Never retries on low confidence.
        public var temperatureFallback: Bool = true
        public var compressionRatioThreshold: Float = 2.4
        /// A window is treated as silence when `avgLogprob < logprobThreshold` and either
        /// `noSpeechProb > noSpeechThreshold` (mlx-whisper's rule) or its audio has no voice (`NoSpeechGate`).
        /// nil disables.
        public var noSpeechThreshold: Float? = 0.6
        public var logprobThreshold: Float = -1.0
        /// Skip decoding when no 100 ms frame reaches this RMS (0.002 ≈ -54 dBFS). nil disables.
        public var silenceGateRMS: Float? = 0.002
        /// Cut leading/trailing silence or room noise before decoding (`SpeechTrimmer`); Whisper fills
        /// long non-speech tails with invented outros. nil disables.
        public var trimSilence: SpeechTrimmer.Parameters? = SpeechTrimmer.Parameters()
        /// Drop "Продолжение следует..."-style phrases and collapse trailing repetition loops.
        public var stripHallucinations: Bool = true
        /// Attention kernel. `.reference` replays mlx-whisper's explicit q·kᵀ/softmax op order (measured: same ~2 % fp16
        /// deviation from Python as `.fused`, ~8 % slower); `.fused` uses MLXFast.scaledDotProductAttention.
        public var attention: WhisperAttentionImplementation = .fused
        /// Upper bound for MLX's buffer cache (freed GPU buffers kept for reuse), in bytes, applied when
        /// the model loads. MLX's own default is ~1.5× the GPU working set (effectively unbounded on a
        /// 16 GB Mac), which is why the process kept growing with every dictation. nil = leave MLX's default.
        public var cacheLimit: Int? = 0
        /// Drop the whole MLX buffer cache after every transcription (not only after > 60 s recordings).
        public var trimCacheAfterTranscribe: Bool = true
        /// Sync the encoder graph every N blocks to bound the activation peak (0 = never; see
        /// `AudioEncoder.evalEvery`). Measured on M1 Pro: 4 cuts the transient of a pass from ~0.6 GB
        /// (fp16) / ~0.8 GB (8-bit) to ~0.2 GB at no measurable latency cost.
        public var encoderEvalInterval: Int = 4
        /// Quantize an fp16 checkpoint in memory after loading (experiments; nil = load as is).
        public var quantizeOnLoad: WhisperModel.LoadTimeQuantization? = nil
        /// Transcribe while recording (`IncrementalTranscribing`): a recording longer than one
        /// window is cut by `WindowPlan` and each window is decoded as soon as it can no longer change, so at
        /// release only the tail is left. Recordings that fit one window are unaffected. false = today's
        /// one-shot path for every recording and `prefetch` does nothing — the one switch for the feature.
        public var transcribeWhileRecording: Bool = true
        public init() {}
    }

    public struct PrepareReport: Sendable {
        public var downloaded = false
        public var downloadTime: TimeInterval = 0
        public var loadTime: TimeInterval = 0
        public var warmupTime: TimeInterval = 0
        /// Highest MLX allocator usage while loading (fp16 weights + conversion temporaries), bytes.
        public var loadPeakMemory: Int = 0
    }

    /// Where the time went in the last `transcribe()` and what the decoder saw, for benchmarking.
    public struct Diagnostics: Sendable {
        /// Decoder text before the hallucination filter (windows joined).
        public var rawText = ""
        public var promptTokens = 0
        public var melTime: TimeInterval = 0
        public var encodeTime: TimeInterval = 0
        public var decodeTime: TimeInterval = 0
        /// Generated tokens (all windows, final candidates).
        public var tokens = 0
        /// Decoder passes (1 per window + retries).
        public var candidates = 0
        public var windows = 0
        /// Worst over windows.
        public var avgLogprob: Float = 0
        /// Worst over windows.
        public var compressionRatio: Float = 0
        public var noSpeechProb: Float = 0
        /// Temperature of the pass that produced the result (max over windows).
        public var temperature: Float = 0
        public var silenceGated = false
        public var peakRMS: Float = 0
        /// Seconds cut by `SpeechTrimmer` before decoding.
        public var trimmedLeading: Double = 0
        public var trimmedTrailing: Double = 0
        /// Language probabilities from auto-detection (ru/en), when it ran.
        public var languageProbs: [String: Float] = [:]
        /// Highest MLX allocator usage (weights + live activations + cache) during this transcription, bytes.
        public var mlxPeakMemory: Int = 0
        /// Windows whose result was ready from transcribing while recording (the rest were decoded at release).
        public var prefetchedWindows = 0
    }

    /// Languages a legacy `.auto` context resolves to (contexts with `languages` use those instead,
    /// see `DictationLanguages.candidates`).
    public static let allowedLanguages: [String] = ["ru", "en"]

    public let options: Options
    public let manager: MLXWhisperModelManager
    public private(set) var lastPrepare: PrepareReport?
    public private(set) var lastDiagnostics = Diagnostics()

    private var runtime: WhisperRuntime?
    private var preparing: Task<Void, Error>?
    /// Prompt tokens per (framing language, vocabulary, options); a few entries, one per dictation language.
    private var promptCache: [String: [Int]] = [:]

    /// Transcribe while recording: windows decoded (or being decoded) ahead of release, keyed by everything
    /// their result depends on. Text lives here in memory only until `transcribe` uses it or the session is
    /// discarded; it is never logged.
    private struct WindowKey: Hashable {
        var window: WindowPlan.Window
        var fingerprint: UInt64
        var requestedLanguage: String?
        var candidates: [String]
        var promptTokens: [Int]
        var promptsByLanguage: [String: [Int]]
    }
    private var prefetched: [WindowKey: Task<WhisperRuntime.WindowOutput, Error>] = [:]
    /// Per recording: its windows in order (index = window number) and the task of the last one, which the
    /// next one waits for (it needs the language window 1 detected; MLX runs one pass at a time anyway).
    private var sessions: [Int: (keys: [WindowKey], last: Task<WhisperRuntime.WindowOutput, Error>?)] = [:]

    public init(options: Options = Options(), manager: MLXWhisperModelManager = MLXWhisperModelManager()) {
        self.options = options
        self.manager = manager
    }

    // MARK: - Transcriber

    public var isReady: Bool { runtime != nil }

    /// Loads and warms up an installed model. Never downloads: a missing model fails with
    /// `MLXWhisperModelError.notInstalled` — downloads happen only through `MLXWhisperModelManager.download`,
    /// on an explicit user action. Progress: 0–0.7 checks, 0.7–0.9 load, 0.9–1 warm-up.
    /// Concurrent callers share one in-flight preparation; cancelling the caller cancels it (the
    /// half-loaded model is dropped instead of lingering in memory next to its replacement).
    public func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {
        if runtime != nil { progress(1); return }
        if let preparing {
            try await withTaskCancellationHandler {
                try await preparing.value
            } onCancel: {
                preparing.cancel()
            }
            progress(1)
            return
        }
        let task = Task { try await self.prepareUncached(progress: progress) }
        preparing = task
        defer { preparing = nil }
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func prepareUncached(progress: @escaping @Sendable (Double) -> Void) async throws {
        var report = PrepareReport()
        let directory: URL
        if let dir = options.modelDirectory {
            directory = dir
        } else {
            guard manager.isInstalled(options.modelID) else { throw MLXWhisperModelError.notInstalled(options.modelID) }
            directory = manager.directory(for: options.modelID)
        }
        progress(0.7)
        try Task.checkCancellation()

        let t1 = Date()
        Memory.peakMemory = 0  // reset; read back after the load
        let loaded = try await WhisperRuntime.load(directory: directory, options: options)
        report.loadTime = Date().timeIntervalSince(t1)
        report.loadPeakMemory = Memory.peakMemory
        if Task.isCancelled { await loaded.unload(); throw CancellationError() }
        progress(0.9)

        // First pass compiles the Metal kernels and allocates the buffers; do it now so the first
        // dictation does not pay for it.
        let t2 = Date()
        _ = try await loaded.transcribe(
            samples: Self.warmupSamples(),
            request: WhisperRuntime.Request(language: "ru", candidates: ["ru"], promptTokens: [], promptsByLanguage: [:],
                                            sampleLength: 8,
                                            temperatureFallback: false, compressionRatioThreshold: 2.4,
                                            noSpeechThreshold: nil, logprobThreshold: -1))
        report.warmupTime = Date().timeIntervalSince(t2)
        if Task.isCancelled { await loaded.unload(); throw CancellationError() }

        runtime = loaded
        lastPrepare = report
        progress(1)
    }

    /// Releases the model and MLX buffers. `prepare()` loads it again.
    public func unload() async {
        for id in Array(sessions.keys) { discard(session: id) }
        if let runtime { await runtime.unload() }
        runtime = nil
    }

    public func transcribe(_ audio: AudioBuffer, context: DictationContext) async throws -> Transcription {
        if runtime == nil { try await prepare { _ in } }
        guard let runtime else { throw MLXWhisperError.notPrepared }

        let start = Date()
        var diag = Diagnostics()
        defer { lastDiagnostics = diag }

        guard audio.duration >= 0.2 else {
            return Transcription(text: "", detectedLanguage: nil, processingTime: Date().timeIntervalSince(start),
                                 notes: ["asr.tooShort"])
        }
        diag.peakRMS = Self.peakFrameRMS(audio.samples)
        if let gate = options.silenceGateRMS, diag.peakRMS < gate {
            diag.silenceGated = true
            return Transcription(text: "", detectedLanguage: nil, processingTime: Date().timeIntervalSince(start),
                                 notes: ["asr.silenceGate"])
        }

        let candidates = DictationLanguages.candidates(for: context)
        let requested: String? = candidates.count == 1 ? candidates[0] : nil
        let (promptTokens, promptsByLanguage) = prompts(for: context, requested: requested, candidates: candidates,
                                                        runtime: runtime)
        diag.promptTokens = promptTokens.count

        if options.transcribeWhileRecording,
           let plan = WindowPlan.final(audio.samples, trim: options.trimSilence) {
            return try await transcribeWindows(audio.samples, plan: plan, requested: requested, candidates: candidates,
                                               promptTokens: promptTokens, promptsByLanguage: promptsByLanguage,
                                               runtime: runtime, start: start, diag: &diag)
        }

        var samples = audio.samples
        var notes: [String] = []
        if let trim = options.trimSilence {
            let span = SpeechTrimmer.speechRange(samples, sampleRate: AudioBuffer.sampleRate, parameters: trim)
            if span.isTrimmed {
                samples = Array(samples[span.range])
                diag.trimmedLeading = span.leadingSeconds
                diag.trimmedTrailing = span.trailingSeconds
                notes.append(String(format: "asr.trimmed lead %.2f s trail %.2f s", span.leadingSeconds, span.trailingSeconds))
            }
        }

        let request = WhisperRuntime.Request(
            language: requested, candidates: candidates, promptTokens: promptTokens,
            promptsByLanguage: promptsByLanguage, sampleLength: 224,
            temperatureFallback: options.temperatureFallback,
            compressionRatioThreshold: options.compressionRatioThreshold,
            noSpeechThreshold: options.noSpeechThreshold, logprobThreshold: options.logprobThreshold)
        let result = try await runtime.transcribe(samples: samples, request: request)

        diag.rawText = result.text
        diag.melTime = result.melTime
        diag.encodeTime = result.encodeTime
        diag.decodeTime = result.decodeTime
        diag.tokens = result.tokens
        diag.candidates = result.candidates
        diag.windows = result.windows
        diag.avgLogprob = result.avgLogprob
        diag.compressionRatio = result.compressionRatio
        diag.noSpeechProb = result.noSpeechProb
        diag.temperature = result.temperature
        diag.languageProbs = result.languageProbs
        diag.mlxPeakMemory = result.mlxPeakMemory

        // Labels for the app log: why text is missing or shorter (windows, budget, filter rule).
        if result.windows > 1 { notes.append("windows \(result.windows)") }
        notes += result.skippedWindows.map { "asr.window\($0).noSpeech" }
        notes += result.budgetWindows.map { "asr.window\($0).tokenBudget" }
        return finish(result.text, windowTexts: result.windowTexts, samples: samples, language: result.language,
                      notes: notes, start: start)
    }

    /// Output filter + the result (both paths). `samples`: the audio Whisper saw, for the filter's voice check.
    /// `windowTexts`: the texts `raw` was joined from (one per window), so a credit ending a window other
    /// than the last is cut before it lands mid-text.
    private func finish(_ raw: String, windowTexts: [String], samples: [Float], language: String, notes: [String],
                        start: Date) -> Transcription {
        var notes = notes
        var text = raw
        if options.stripHallucinations {
            var joined = raw
            if windowTexts.count > 1 {
                let windows = WhisperOutputFilter.joinWindows(windowTexts)
                joined = windows.text
                notes += windows.rules
            }
            // A stock phrase as the whole output is dropped only when the audio Whisper saw has no voice.
            let filtered = WhisperOutputFilter.cleanDetailed(joined, hasVoice: { VoicingDetector.hasVoice(samples) })
            text = filtered.text
            notes += filtered.rules
            // A decoding loop that survived the retries: keep one occurrence of the repeated phrase.
            let looped = PhraseLoopCollapser.collapse(text)
            if looped.collapsed {
                text = looped.text
                notes.append("asr.loopCollapsed")
            }
        }
        if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { notes.append("asr.empty") }
        return Transcription(text: text, detectedLanguage: language, processingTime: Date().timeIntervalSince(start),
                             notes: notes)
    }

    // MARK: - Transcribe while recording

    /// A recording longer than one window: its `WindowPlan` windows in order, each taken from what was
    /// decoded while recording when its fingerprint matches, decoded now otherwise. Same per-window decode,
    /// language handling (window 1 detects, the rest follow), joining and output filter as the one-shot path.
    private func transcribeWindows(_ samples: [Float], plan: [WindowPlan.Window], requested: String?, candidates: [String],
                                   promptTokens: [Int], promptsByLanguage: [String: [Int]], runtime: WhisperRuntime,
                                   start: Date, diag: inout Diagnostics) async throws -> Transcription {
        let request = windowRequest(language: requested, candidates: candidates, promptTokens: promptTokens,
                                    promptsByLanguage: promptsByLanguage)
        var language = requested
        var texts: [String] = []
        var notes: [String] = []
        var worstLogprob: Float = .infinity
        for (index, window) in plan.enumerated() {
            try Task.checkCancellation()
            let key = WindowKey(window: window, fingerprint: WindowPlan.fingerprint(samples, window),
                                requestedLanguage: requested, candidates: candidates, promptTokens: promptTokens,
                                promptsByLanguage: promptsByLanguage)
            var output: WhisperRuntime.WindowOutput?
            if let task = prefetched.removeValue(forKey: key),
               let ready = try? await task.value, language == nil || ready.language == language {
                output = ready
                diag.prefetchedWindows += 1
            }
            if output == nil {
                output = try await runtime.transcribeWindow(melInput: WindowPlan.melInput(samples, window),
                                                            language: language, request: request)
            }
            let w = output!
            if language == nil {
                language = w.language
                diag.languageProbs = w.languageProbs
            }
            diag.melTime += runtime.seconds(w.melTime)
            diag.encodeTime += runtime.seconds(w.encodeTime)
            diag.decodeTime += runtime.seconds(w.decodeTime)
            diag.candidates += w.candidates
            diag.windows += 1
            diag.noSpeechProb = max(diag.noSpeechProb, w.noSpeechProb)
            worstLogprob = min(worstLogprob, w.avgLogprob)
            diag.compressionRatio = max(diag.compressionRatio, w.compressionRatio)
            diag.temperature = max(diag.temperature, w.temperature)
            diag.mlxPeakMemory = max(diag.mlxPeakMemory, w.mlxPeakMemory)
            if w.isSilence {
                notes.append("asr.window\(index + 1).noSpeech")
                continue
            }
            if w.hitTokenBudget { notes.append("asr.window\(index + 1).tokenBudget") }
            diag.tokens += w.tokens
            if !w.text.isEmpty { texts.append(w.text) }
        }
        diag.avgLogprob = worstLogprob.isFinite ? worstLogprob : 0
        diag.trimmedLeading = Double(plan[0].range.lowerBound) / AudioBuffer.sampleRate
        diag.trimmedTrailing = Double(samples.count - plan[plan.count - 1].range.upperBound) / AudioBuffer.sampleRate
        diag.rawText = texts.joined(separator: " ")
        var head: [String] = []
        if diag.trimmedLeading > 0 || diag.trimmedTrailing > 0 {
            head.append(String(format: "asr.trimmed lead %.2f s trail %.2f s", diag.trimmedLeading, diag.trimmedTrailing))
        }
        head.append("windows \(plan.count) (ready at release \(diag.prefetchedWindows))")
        return finish(diag.rawText, windowTexts: texts, samples: samples, language: language ?? candidates[0],
                      notes: head + notes, start: start)
    }

    private func windowRequest(language: String?, candidates: [String], promptTokens: [Int],
                               promptsByLanguage: [String: [Int]]) -> WhisperRuntime.Request {
        WhisperRuntime.Request(
            language: language, candidates: candidates, promptTokens: promptTokens,
            promptsByLanguage: promptsByLanguage, sampleLength: 224,
            temperatureFallback: options.temperatureFallback,
            compressionRatioThreshold: options.compressionRatioThreshold,
            noSpeechThreshold: options.noSpeechThreshold, logprobThreshold: options.logprobThreshold)
    }

    /// `IncrementalTranscribing`: starts decoding every window of `session` that has settled and is not
    /// started yet, in order, and returns once they are queued. Never loads the model: while it is not
    /// ready, it asks to be called again a second later.
    public func prefetch(_ audio: AudioBuffer, context: DictationContext, session: Int) async -> Int? {
        guard options.transcribeWhileRecording else { return nil }
        // The caller stopped polling (release, Esc) before this call got its turn: it may already have
        // discarded the session, which must not come back. (No suspension point below: the rest is atomic.)
        guard !Task.isCancelled else { return nil }
        guard let runtime else { return audio.samples.count + Int(AudioBuffer.sampleRate) }
        let settled = WindowPlan.settled(audio.samples, trim: options.trimSilence)
        guard settled.windows.count > (sessions[session]?.keys.count ?? 0) else { return settled.nextCheck }

        let candidates = DictationLanguages.candidates(for: context)
        let requested: String? = candidates.count == 1 ? candidates[0] : nil
        let (promptTokens, promptsByLanguage) = prompts(for: context, requested: requested, candidates: candidates,
                                                        runtime: runtime)
        var entry = sessions[session] ?? ([], nil)
        let request = windowRequest(language: requested, candidates: candidates, promptTokens: promptTokens,
                                    promptsByLanguage: promptsByLanguage)
        for index in entry.keys.count..<max(entry.keys.count, settled.windows.count) {
            let window = settled.windows[index]
            let key = WindowKey(window: window, fingerprint: WindowPlan.fingerprint(audio.samples, window),
                                requestedLanguage: requested, candidates: candidates, promptTokens: promptTokens,
                                promptsByLanguage: promptsByLanguage)
            let input = WindowPlan.melInput(audio.samples, window)
            let previous = entry.last
            let task = Task<WhisperRuntime.WindowOutput, Error> {
                var language = requested
                if language == nil, let previous { language = try await previous.value.language }
                try Task.checkCancellation()
                return try await runtime.transcribeWindow(melInput: input, language: language, request: request)
            }
            prefetched[key] = task
            entry.keys.append(key)
            entry.last = task
        }
        sessions[session] = entry
        // A safety net: the controller discards every session; never keep more than a few around.
        while sessions.count > 4, let oldest = sessions.keys.min() { discard(session: oldest) }
        return settled.nextCheck
    }

    public func discardPrefetch(session: Int) async {
        discard(session: session)
    }

    private func discard(session: Int) {
        guard let entry = sessions.removeValue(forKey: session) else { return }
        for key in entry.keys { prefetched.removeValue(forKey: key)?.cancel() }
    }

    /// Debug: encoder features of the first 30 s window and the top first-step logits, for comparing
    /// against mlx-whisper. Returns (features [nAudioCtx * nAudioState] float32, prompt ids, top (token, logit)).
    public func probe(_ audio: AudioBuffer, promptTokens: [Int], language: String, top: Int = 10) async throws -> (features: [Float], initialTokens: [Int], topLogits: [(Int, Float)]) {
        if runtime == nil { try await prepare { _ in } }
        guard let runtime else { throw MLXWhisperError.notPrepared }
        return try await runtime.probe(samples: audio.samples, promptTokens: promptTokens, language: language, top: top)
    }

    // MARK: - Helpers

    private func promptTokens(for context: DictationContext, language: String?, runtime: WhisperRuntime) -> [Int] {
        if let custom = options.customPrompt {
            return runtime.encodePrompt(" " + custom.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard options.useVocabularyPrompt, !context.vocabulary.isEmpty else { return [] }
        return cachedPromptTokens(for: context.vocabulary, language: language, runtime: runtime)
    }

    /// The vocabulary prompt for a forced language, or — when detecting among several — one per candidate:
    /// a window is decoded with the prompt framed in the language it was detected in (`promptsByLanguage`);
    /// `fallback` is used when no per-language prompt applies.
    private func prompts(for context: DictationContext, requested: String?, candidates: [String],
                         runtime: WhisperRuntime) -> (fallback: [Int], byLanguage: [String: [Int]]) {
        let fallback = promptTokens(for: context, language: WhisperPrompt.framingLanguage(requested: requested, candidates: candidates),
                                    runtime: runtime)
        guard requested == nil, options.customPrompt == nil, !fallback.isEmpty else { return (fallback, [:]) }
        var byLanguage: [String: [Int]] = [:]
        for language in candidates {
            byLanguage[language] = promptTokens(
                for: context, language: WhisperPrompt.framingLanguage(decoding: language, candidates: candidates), runtime: runtime)
        }
        return (fallback, byLanguage)
    }

    private func cachedPromptTokens(for vocabulary: [String], language: String?, runtime: WhisperRuntime) -> [Int] {
        let key = "\(language ?? "auto")|\(options.maxPromptTokens)|\(options.prioritizePromptTerms)|\(vocabulary.joined(separator: "\u{1F}"))"
        if let cached = promptCache[key] { return cached }
        let ordered = options.prioritizePromptTerms ? WhisperPrompt.prioritize(vocabulary) : vocabulary
        let tokens = WhisperPrompt.tokens(for: ordered, language: language, maxTokens: options.maxPromptTokens) {
            runtime.encodePrompt($0)
        } ?? []
        if promptCache.count >= 16 { promptCache.removeAll() }  // the vocabulary changed: start over
        promptCache[key] = tokens
        return tokens
    }

    /// Loudest 100 ms frame, as RMS.
    static func peakFrameRMS(_ samples: [Float]) -> Float {
        let frame = 1600
        var peak: Float = 0
        var i = 0
        while i < samples.count {
            let end = min(i + frame, samples.count)
            var sum: Float = 0
            for j in i..<end { sum += samples[j] * samples[j] }
            peak = max(peak, (sum / Float(end - i)).squareRoot())
            i = end
        }
        return peak
    }

    /// 1.5 s of faint deterministic noise: runs every stage once without decoding garbage for long.
    private static func warmupSamples() -> [Float] {
        var state: UInt32 = 0x9E37_79B9
        return (0..<24_000).map { _ in
            state = state &* 1_664_525 &+ 1_013_904_223
            return (Float(state >> 8) / Float(1 << 24) - 0.5) * 0.002
        }
    }
}

// MARK: - Runtime (owns the MLX objects; all work on one serial queue)

/// Owns the model, tokenizer and decoder and runs every MLX operation on a dedicated serial queue.
/// MLX arrays are not `Sendable`; serializing every access through `queue` is what makes the
/// `@unchecked Sendable` sound. Inference blocks a GCD thread, not the Swift cooperative pool.
final class WhisperRuntime: @unchecked Sendable {
    struct Request: Sendable {
        /// nil = detect among `candidates`.
        var language: String?
        /// Languages detection may pick (never empty); the first is the fallback.
        var candidates: [String]
        var promptTokens: [Int]
        /// Detecting among several languages: the prompt framed in each; the detected one is used.
        var promptsByLanguage: [String: [Int]]
        var sampleLength: Int
        var temperatureFallback: Bool
        var compressionRatioThreshold: Float
        var noSpeechThreshold: Float?
        var logprobThreshold: Float
    }

    struct Output: Sendable {
        var text: String
        var language: String
        var languageProbs: [String: Float]
        var melTime: TimeInterval
        var encodeTime: TimeInterval
        var decodeTime: TimeInterval
        var tokens: Int
        var candidates: Int
        var windows: Int
        var avgLogprob: Float
        var compressionRatio: Float
        var noSpeechProb: Float
        var temperature: Float
        var mlxPeakMemory: Int
        /// 1-based windows dropped by the no-speech gate.
        var skippedWindows: [Int] = []
        /// 1-based windows whose decode ran out of tokens (text of that window may be cut short).
        var budgetWindows: [Int] = []
        /// Each non-empty window's text in order (`text` is them joined), for the per-window output filter.
        var windowTexts: [String] = []
    }

    private let queue = DispatchQueue(label: "app.fenny.whisper", qos: .userInitiated) // named in crash reports
    private var model: WhisperModel?
    private var decoder: WhisperDecoder?
    private let tokenizer: WhisperTokenizer
    private let melFilters: MLXArray
    private let trimCache: Bool

    private init(model: WhisperModel, tokenizer: WhisperTokenizer, melFilters: MLXArray, trimCache: Bool) {
        self.model = model
        self.tokenizer = tokenizer
        self.melFilters = melFilters
        self.trimCache = trimCache
        self.decoder = WhisperDecoder(model: model, tokenizer: tokenizer)
    }

    static func load(directory: URL, options: MLXWhisperTranscriber.Options) async throws -> WhisperRuntime {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<WhisperRuntime, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Swift.Result { try GPUWorkGate.shared.run {
                    if let cacheLimit = options.cacheLimit { Memory.cacheLimit = cacheLimit }
                    let model = try WhisperModel.load(directory: directory, attention: options.attention,
                                                      quantizeOnLoad: options.quantizeOnLoad)
                    model.encoder.evalEvery = options.encoderEvalInterval
                    let tokenizer = try WhisperTokenizer.multilingual(numLanguages: model.dims.numLanguages)
                    let filters = try WhisperAudio.melFilters(nMels: model.dims.nMels)
                    // Loading goes through MLX's allocator too (safetensors → fp16 buffers); whatever
                    // temporaries it left in the cache are not needed again.
                    Memory.clearCache()
                    return WhisperRuntime(model: model, tokenizer: tokenizer, melFilters: filters,
                                          trimCache: options.trimCacheAfterTranscribe)
                } })
            }
        }
    }

    /// Every body passes `GPUWorkGate.shared` on the queue itself, so work queued before the app began to quit
    /// (windows prefetched during a recording) does not start after it (`MLXShutdown`).
    private func run<R: Sendable>(_ body: @escaping @Sendable () throws -> R) async throws -> R {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<R, Error>) in
            queue.async { continuation.resume(with: Swift.Result { try GPUWorkGate.shared.run(body) }) }
        }
    }

    /// Pure CPU and thread-safe; no need for the queue.
    func encodePrompt(_ text: String) -> [Int] {
        tokenizer.encode(text)
    }

    func unload() async {
        _ = try? await run { [self] in
            decoder = nil
            model = nil
            Memory.clearCache()
        }
    }

    func transcribe(samples: [Float], request: Request) async throws -> Output {
        try await run { [self] in
            defer {
                // Freed GPU buffers stay in MLX's cache (and in the process footprint) until something
                // reuses them or the cache is cleared. Long recordings leave especially large ones
                // (mel frames, windows); by default everything is dropped after every pass.
                if trimCache || samples.count > Self.cacheTrimThreshold { Memory.clearCache() }
            }
            return try transcribeSync(samples: samples, request: request)
        }
    }

    /// 60 s of 16 kHz audio.
    static let cacheTrimThreshold = 60 * 16_000

    private func transcribeSync(samples: [Float], request: Request) throws -> Output {
        guard model != nil, let decoder else { throw MLXWhisperError.unloaded }
        let clock = ContinuousClock()
        Memory.peakMemory = 0  // the setter resets the counter; read back at the end

        // Mel over the audio plus a 30 s zero tail (exactly what mlx-whisper's transcribe does), then windows
        // of at most 30 s of content frames, zero-padded in the mel domain. A long recording is cut in its
        // pauses (SpeechWindowing), not every 30 s mid-word — the model stumbled on such seams.
        let t0 = clock.now
        let mel = WhisperAudio.logMelSpectrogram(samples, filters: melFilters, padding: WhisperAudio.nSamples)
        let contentFrames = mel.dim(0) - WhisperAudio.nFrames
        eval(mel)
        let melTime = clock.now - t0

        var encodeTime: Duration = .zero
        var decodeTime: Duration = .zero
        var texts: [String] = []
        var language = request.language
        var languageProbs: [String: Float] = [:]
        var tokens = 0, candidates = 0, windows = 0
        var worstLogprob: Float = .infinity
        var worstRatio: Float = 0
        var noSpeechProb: Float = 0
        var temperature: Float = 0
        var skippedWindows: [Int] = []
        var budgetWindows: [Int] = []

        let cuts = contentFrames > WhisperAudio.nFrames
            ? SpeechWindowing.cuts(energies: SpeechWindowing.frameEnergies(samples, hop: WhisperAudio.hopLength),
                                   contentFrames: contentFrames, maxFrames: WhisperAudio.nFrames)
            : [contentFrames]
        var seek = 0
        for cut in cuts where cut > seek {
            let segment = WhisperAudio.padOrTrim(mel[seek..<cut])
            // The window's own audio, for the no-speech gate's voice check (run only after a failed decode).
            let from = min(seek * WhisperAudio.hopLength, samples.count)
            let to = min(cut * WhisperAudio.hopLength, samples.count)
            seek = cut
            windows += 1

            let w = decodeWindow(segment, language: language, request: request, decoder: decoder,
                                 audioSeconds: Double(to - from) / Double(WhisperAudio.sampleRate),
                                 hasVoice: { VoicingDetector.hasVoice(Array(samples[from..<to])) })
            encodeTime += w.encodeTime
            decodeTime += w.decodeTime
            candidates += w.candidates
            if language == nil {
                languageProbs = w.languageProbs
                language = w.language
            }
            noSpeechProb = max(noSpeechProb, w.noSpeechProb)
            worstLogprob = min(worstLogprob, w.avgLogprob)
            worstRatio = max(worstRatio, w.compressionRatio)
            temperature = max(temperature, w.temperature)
            if w.isSilence {
                skippedWindows.append(windows)
                continue  // silence
            }
            if w.hitTokenBudget { budgetWindows.append(windows) }
            tokens += w.tokens
            if !w.text.isEmpty { texts.append(w.text) }
        }

        return Output(
            text: texts.joined(separator: " "),
            language: language ?? request.candidates.first ?? "en",
            languageProbs: languageProbs,
            melTime: seconds(melTime), encodeTime: seconds(encodeTime), decodeTime: seconds(decodeTime),
            tokens: tokens, candidates: candidates, windows: windows,
            avgLogprob: worstLogprob.isFinite ? worstLogprob : 0,
            compressionRatio: worstRatio, noSpeechProb: noSpeechProb, temperature: temperature,
            mlxPeakMemory: Memory.peakMemory, skippedWindows: skippedWindows, budgetWindows: budgetWindows,
            windowTexts: texts)
    }

    /// One decoded 30 s window.
    struct WindowOutput: Sendable {
        var text: String
        /// Language the window was decoded in (detected when the request left it open).
        var language: String
        /// Set when this window ran the detection.
        var languageProbs: [String: Float]
        var encodeTime: Duration
        var decodeTime: Duration
        var melTime: Duration = .zero
        var tokens: Int
        var candidates: Int
        var avgLogprob: Float
        var compressionRatio: Float
        var noSpeechProb: Float
        var temperature: Float
        var hitTokenBudget: Bool
        /// Dropped by the no-speech gate.
        var isSilence: Bool
        var mlxPeakMemory: Int = 0
    }

    /// Encoder, language detection (when `language` is nil), greedy decode, temperature fallback and the
    /// no-speech verdict for one `[nFrames, nMels]` window. The single place both paths decode a window.
    private func decodeWindow(_ segment: MLXArray, language: String?, request: Request, decoder: WhisperDecoder,
                              audioSeconds: Double, hasVoice: () -> Bool) -> WindowOutput {
        let clock = ContinuousClock()
        let t1 = clock.now
        let features = decoder.encode(mel: segment)
        let encodeTime = clock.now - t1

        let t2 = clock.now
        var language = language
        var languageProbs: [String: Float] = [:]
        if language == nil {
            let probs = decoder.detectLanguage(features: features, candidates: request.candidates)
            languageProbs = probs
            language = probs.max { $0.value < $1.value }?.key ?? request.candidates.first ?? "en"
        }
        // The prompt framed in the language this window is decoded in (detected or forced).
        var options = WhisperDecodeOptions(language: language!,
                                           promptTokens: request.promptsByLanguage[language!] ?? request.promptTokens,
                                           temperature: 0, sampleLength: request.sampleLength)
        var result = decoder.decode(features: features, options: options)
        var candidates = 1
        // A looping decode (budget hit or too compressible) is retried warmer, like OpenAI's Whisper
        // (0.2 → 0.8), until one isn't looping; otherwise the least repetitive one is kept and the loop
        // itself is cut afterwards (PhraseLoopCollapser). One 0.2 retry let «Kafka, Vue, Kafka, Vue…» through.
        if request.temperatureFallback, isRepetitive(result, threshold: request.compressionRatioThreshold) {
            for temperature: Float in [0.2, 0.4, 0.6, 0.8] {
                options.temperature = temperature
                let retry = decoder.decode(features: features, options: options)
                candidates += 1
                if !isRepetitive(retry, threshold: request.compressionRatioThreshold) {
                    result = retry
                    break
                }
                if retry.compressionRatio < result.compressionRatio { result = retry }
            }
        }
        let decodeTime = clock.now - t2
        let silent = NoSpeechGate.isSilence(avgLogprob: result.avgLogprob, noSpeechProb: result.noSpeechProb,
                                            logprobThreshold: request.logprobThreshold,
                                            noSpeechThreshold: request.noSpeechThreshold,
                                            loop: result.hitTokenBudget
                                                ? .init(tokens: result.tokens.count, audioSeconds: audioSeconds) : nil,
                                            hasVoice: hasVoice)
        return WindowOutput(
            text: result.text, language: language!, languageProbs: languageProbs,
            encodeTime: encodeTime, decodeTime: decodeTime, tokens: result.tokens.count, candidates: candidates,
            avgLogprob: result.avgLogprob, compressionRatio: result.compressionRatio, noSpeechProb: result.noSpeechProb,
            temperature: result.temperature, hitTokenBudget: result.hitTokenBudget, isSilence: silent)
    }

    /// One window of a long recording from its `WindowPlan.melInput` (transcribe while recording, and the
    /// final pass over a recording longer than one window). `language` nil = detect.
    func transcribeWindow(melInput: [Float], language: String?, request: Request) async throws -> WindowOutput {
        try await run { [self] in
            defer { if trimCache { Memory.clearCache() } }
            guard model != nil, let decoder else { throw MLXWhisperError.unloaded }
            Memory.peakMemory = 0
            let clock = ContinuousClock()
            let t0 = clock.now
            let mel = WhisperAudio.logMelWindow(melInput, filters: melFilters)
            let segment = WhisperAudio.padOrTrim(mel)
            eval(segment)
            let melTime = clock.now - t0
            var out = decodeWindow(segment, language: language, request: request, decoder: decoder,
                                   audioSeconds: Double(melInput.count) / Double(WhisperAudio.sampleRate),
                                   hasVoice: { VoicingDetector.hasVoice(melInput) })
            out.melTime = melTime
            out.mlxPeakMemory = Memory.peakMemory
            return out
        }
    }

    func probe(samples: [Float], promptTokens: [Int], language: String, top: Int) async throws -> (features: [Float], initialTokens: [Int], topLogits: [(Int, Float)]) {
        try await run { [self] in
            guard let decoder else { throw MLXWhisperError.unloaded }
            let mel = WhisperAudio.logMelSpectrogram(samples, filters: melFilters, padding: WhisperAudio.nSamples)
            let contentFrames = mel.dim(0) - WhisperAudio.nFrames
            let segment = WhisperAudio.padOrTrim(mel[0..<min(WhisperAudio.nFrames, contentFrames)])
            let features = decoder.encode(mel: segment)
            let (initial, logits) = decoder.firstStepLogits(features: features, options: WhisperDecodeOptions(language: language, promptTokens: promptTokens))
            let values = logits.asArray(Float.self)
            let ranked = values.enumerated().sorted { $0.element > $1.element }.prefix(top).map { ($0.offset, $0.element) }
            return (features.asType(.float32).asArray(Float.self), initial, Array(ranked))
        }
    }

    private func isRepetitive(_ r: WhisperDecodeResult, threshold: Float) -> Bool {
        r.hitTokenBudget || r.compressionRatio > threshold
    }

    func seconds(_ d: Duration) -> TimeInterval {
        let (s, attos) = d.components
        return Double(s) + Double(attos) / 1e18
    }
}
