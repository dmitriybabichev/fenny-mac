import Foundation
import MLX
import FennyCore
import FennyWhisperMLX

// whisper-mlx-cli — harness for FennyWhisperMLX (Whisper large-v3-turbo on MLX Swift).
// Build with xcodebuild (Metal shaders), see Sources/whisper-mlx-cli/README.md.

let usage = """
Usage:
  whisper-mlx-cli list
  whisper-mlx-cli download [model-id]           (default \(MLXWhisperModelManager.defaultModelID))
  whisper-mlx-cli delete <model-id>
  whisper-mlx-cli import <dir> [model-id]       (a local checkpoint, no network)
  whisper-mlx-cli transcribe <file.wav|m4a> [--lang LANG] [--vocab "a,b" | --glossary | --no-prompt] [--repeat N] [--raw] [--no-fallback] [--no-gate] [--no-trim] [--mem]
  whisper-mlx-cli eval <manifest.json>... --name RUN [--lang LANG] [--no-prompt | --vocab "a,b" | --vocab-file f | --glossary] [--out-dir dir] [--limit N] [--raw] [--no-fallback] [--no-trim] [--quiet]
  whisper-mlx-cli stream <file.wav> [--mode incremental|oneshot] [--off] [--poll 0.5] [--repeat N] [--lang auto] [--glossary] [--text-out f]
                                                (plays the file in real time, transcribing as it goes; reports time from the end of audio to text)
  whisper-mlx-cli tokens "text"                 (token ids + roundtrip)
  whisper-mlx-cli mel <file.wav> <out.bin>      (log-mel float32 [frames,128] to compare with Python)
  whisper-mlx-cli voicing <file.wav>...         (whether VoicingDetector hears a voice; the stock-phrase filter relies on it)
  whisper-mlx-cli probe <file.wav> <out-prefix> [--prompt-text "..."] [--lang ru]   (encoder features + top logits; --lang is ru unless given)
Prompt: --prompt-text "..." / --prompt-file f is a raw initial_prompt, as in mlx-whisper (replaces the vocabulary)
Common flags: --model <id>, --model-dir <path> (load from a folder, e.g. ~/models/whisper-large-v3-turbo),
  --cache-limit <MB>|default (MLX buffer cache limit; default 0), --keep-cache (don't clear the cache after each pass),
  --encoder-eval-every N (sync the encoder graph every N blocks), --quantize all|encoder|decoder:<bits> (quantize fp16 in memory),
  --models-root <dir> (another models folder for list/download/delete/import)
Models are never downloaded implicitly: run download (or import) before transcribe.
Languages: auto, en, es, de, fr, pt, ru (default auto).
"""

func stderr(_ s: String, newline: Bool = true) {
    FileHandle.standardError.write(Data((s + (newline ? "\n" : "")).utf8))
}

func fmtBytes(_ b: Int64) -> String {
    b >= 1_000_000_000 ? String(format: "%.2f GB", Double(b) / 1e9) : String(format: "%.0f MB", Double(b) / 1e6)
}

func fmt(_ t: TimeInterval) -> String { String(format: "%.3f s", t) }

func progressPrinter(_ label: String) -> @Sendable (Double) -> Void {
    { p in stderr("\r\(label) \(Int(p * 100))%   ", newline: false) }
}

/// Resident set size of this process in MB.
func residentMemoryMB() -> Double {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
    let kerr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
        }
    }
    return kerr == KERN_SUCCESS ? Double(info.resident_size) / 1_048_576 : 0
}

func peakMemoryMB() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_maxrss) / 1_048_576
}

/// Physical footprint of this process in MB (what Activity Monitor shows as "Memory"; `footprint(1)`).
func footprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kerr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return kerr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
}

/// One line of process + MLX allocator memory: footprint, RSS, MLX active / cache / peak (MB).
func memoryLine(_ label: String) -> String {
    String(format: "%@: footprint %.0f MB · RSS %.0f MB · MLX active %.0f · cache %.0f · peak %.0f MB",
           label, footprintMB(), residentMemoryMB(),
           Double(Memory.activeMemory) / 1_048_576, Double(Memory.cacheMemory) / 1_048_576, Double(Memory.peakMemory) / 1_048_576)
}

struct Flags {
    var positional: [String] = []
    var values: [String: String] = [:]
    var switches: Set<String> = []
    static let switchNames: Set<String> = ["no-prompt", "raw", "no-gate", "quiet", "glossary", "no-prioritize", "no-fallback", "verbose", "reference-attention", "keep-cache", "mem", "no-trim", "off"]

    init(_ args: ArraySlice<String>) {
        var it = args.makeIterator()
        while let a = it.next() {
            if a.hasPrefix("--") {
                let name = String(a.dropFirst(2))
                if Self.switchNames.contains(name) { switches.insert(name) } else { values[name] = it.next() }
            } else {
                positional.append(a)
            }
        }
    }
}

func makeOptions(_ flags: Flags) -> MLXWhisperTranscriber.Options {
    var options = MLXWhisperTranscriber.Options()
    if let model = flags.values["model"] { options.modelID = model }
    if let dir = flags.values["model-dir"] { options.modelDirectory = URL(fileURLWithPath: dir) }
    options.useVocabularyPrompt = !flags.switches.contains("no-prompt")
    options.stripHallucinations = !flags.switches.contains("raw")
    options.temperatureFallback = !flags.switches.contains("no-fallback")
    options.prioritizePromptTerms = !flags.switches.contains("no-prioritize")
    if flags.switches.contains("no-trim") { options.trimSilence = nil }
    if flags.switches.contains("no-gate") {
        options.silenceGateRMS = nil
        options.noSpeechThreshold = nil
    }
    if let n = Int(flags.values["max-prompt"] ?? "") { options.maxPromptTokens = n }
    if let text = flags.values["prompt-text"] { options.customPrompt = text }
    if flags.switches.contains("reference-attention") { options.attention = .reference }
    if let path = flags.values["prompt-file"] { options.customPrompt = try? String(contentsOfFile: path, encoding: .utf8) }
    // --cache-limit <MB> | default (MLX's own limit); --keep-cache leaves the buffer cache after each pass.
    if let limit = flags.values["cache-limit"] {
        options.cacheLimit = limit == "default" ? nil : (Int(limit) ?? 0) << 20
    }
    if flags.switches.contains("keep-cache") { options.trimCacheAfterTranscribe = false }
    if let n = Int(flags.values["encoder-eval-every"] ?? "") { options.encoderEvalInterval = n }
    // --quantize all:8 | encoder:8 | decoder:4 — quantize an fp16 checkpoint in memory after loading.
    if let spec = flags.values["quantize"] {
        let parts = spec.split(separator: ":")
        if parts.count == 2, let bits = Int(parts[1]) {
            let scope: WhisperModel.LoadTimeQuantization.Scope? = switch parts[0] {
            case "all": .all
            case "encoder": .encoder
            case "decoder": .decoder
            default: nil
            }
            if let scope { options.quantizeOnLoad = WhisperModel.LoadTimeQuantization(scope: scope, bits: bits) }
        }
    }
    return options
}

/// Vocabulary for a run: --vocab list, --vocab-file, --glossary (built-in), or none.
func vocabulary(_ flags: Flags) throws -> (terms: [String], label: String) {
    if flags.switches.contains("no-prompt") { return ([], "none") }
    var terms: [String] = []
    var label = "none"
    if let list = flags.values["vocab"] {
        terms = list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        label = "custom"
    }
    if let path = flags.values["vocab-file"] {
        let text = try String(contentsOfFile: path, encoding: .utf8)
        terms += text.split(whereSeparator: { $0 == "\n" || $0 == "," }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        label = "file:\(URL(fileURLWithPath: path).lastPathComponent)"
    }
    if flags.switches.contains("glossary") {
        terms = Vocabulary.defaultDeveloperGlossary.terms + terms
        label = label == "none" ? "glossary" : "glossary+\(label)"
    }
    return (terms, label)
}

func listModels(_ manager: MLXWhisperModelManager) {
    print("Catalog:")
    for m in MLXWhisperModelManager.catalog {
        let mark = manager.isInstalled(m.id) ? "✓" : " "
        let star = m.id == MLXWhisperModelManager.defaultModelID ? " (default)" : ""
        print("  [\(mark)] \(m.id)\(star)  ~\(fmtBytes(m.approximateSize))")
        print("      \(m.title) — \(m.notes)")
    }
    print("\nOn disk (\(manager.rootDirectory.path)):")
    let installed = manager.installedModels()
    if installed.isEmpty { print("  (nothing)") }
    for m in installed { print("  \(m.id)  \(fmtBytes(m.sizeOnDisk))") }
}

func printDiagnostics(_ d: MLXWhisperTranscriber.Diagnostics, result: Transcription, audio: AudioBuffer, prefix: String) {
    let rtf = result.processingTime / audio.duration
    print("\(prefix)audio \(String(format: "%.2f", audio.duration)) s · transcribe \(fmt(result.processingTime)) · RTF \(String(format: "%.3f", rtf)) · lang \(result.detectedLanguage ?? "?")")
    print("    mel \(fmt(d.melTime)) · encode \(fmt(d.encodeTime)) · decode \(fmt(d.decodeTime)) (\(d.tokens) tok, \(d.promptTokens) prompt, \(d.candidates) cand, \(d.windows) win)")
    print(String(format: "    avg logprob %.2f · compression %.2f · no-speech %.3f · T %.1f · peak RMS %.4f · MLX peak %.0f MB%@", d.avgLogprob, d.compressionRatio, d.noSpeechProb, d.temperature, d.peakRMS, Double(d.mlxPeakMemory) / 1_048_576, d.silenceGated ? " · SILENCE GATED" : ""))
    if d.trimmedLeading > 0 || d.trimmedTrailing > 0 {
        print(String(format: "    trimmed lead %.2f s · trail %.2f s", d.trimmedLeading, d.trimmedTrailing))
    }
}

func transcribe(flags: Flags) async throws {
    guard flags.positional.count >= 2 else { stderr(usage); exit(2) }
    let url = URL(fileURLWithPath: flags.positional[1])
    let language = DictationLanguage(rawValue: flags.values["lang"] ?? "auto") ?? .auto
    let (terms, _) = try vocabulary(flags)
    let repeats = max(1, Int(flags.values["repeat"] ?? "1") ?? 1)

    let audio = try AudioFileLoader.load(url)
    let showMemory = flags.switches.contains("mem")
    if showMemory { print(memoryLine("before load")) }
    let transcriber = MLXWhisperTranscriber(options: makeOptions(flags))
    try await transcriber.prepare(progress: progressPrinter("preparing"))
    stderr("")
    if let r = await transcriber.lastPrepare {
        let dl = r.downloaded ? "download \(fmt(r.downloadTime)) · " : ""
        print("\(dl)load \(fmt(r.loadTime)) · warmup \(fmt(r.warmupTime)) · RSS \(Int(residentMemoryMB())) MB · MLX peak during load \(r.loadPeakMemory / 1_048_576) MB")
    }
    if showMemory { print(memoryLine("after load+warmup")) }

    let context = DictationContext(language: language, languages: language == .auto ? DictationLanguage.supported : [],
                                   vocabulary: terms)
    for i in 1...repeats {
        let result = try await transcriber.transcribe(audio, context: context)
        let d = await transcriber.lastDiagnostics
        printDiagnostics(d, result: result, audio: audio, prefix: repeats > 1 ? "run \(i): " : "")
        if showMemory { print("    " + memoryLine("after run \(i)")) }
        if i == repeats {
            if d.rawText != result.text { print("raw: \(d.rawText)") }
            print("---\n\(result.text)")
        }
    }
    print("RSS \(Int(residentMemoryMB())) MB · peak \(Int(peakMemoryMB())) MB")
    if showMemory {
        try await Task.sleep(for: .seconds(1))
        print(memoryLine("idle 1 s"))
    }
    if flags.switches.contains("verbose") {
        print("MLX active \(Memory.activeMemory / 1_048_576) MB · cache \(Memory.cacheMemory / 1_048_576) MB · peak \(Memory.peakMemory / 1_048_576) MB")
        await transcriber.unload()
        print("after unload: RSS \(Int(residentMemoryMB())) MB · MLX active \(Memory.activeMemory / 1_048_576) MB · cache \(Memory.cacheMemory / 1_048_576) MB")
        try await Task.sleep(for: .seconds(1))
        print("after 1 s: RSS \(Int(residentMemoryMB())) MB")
    }
}

// MARK: eval

struct ManifestItem: Decodable {
    let id: String
    let audio: String
    let ref: String
    let dur: Double?
    let subset: String?
}

struct EvalItem: Encodable {
    let id: String
    let hyp: String
    let sec: Double
    let lang: String?
    let raw: String
    let prompt_tokens: Int
    let avg_logprob: Float
    let compression_ratio: Float
    let no_speech_prob: Float
    let temperature: Float
    let candidates: Int
    let tokens: Int
    let mel_sec: Double
    let encode_sec: Double
    let decode_sec: Double
    let trimmed_lead_sec: Double
    let trimmed_trail_sec: Double
}

struct EvalMeta: Encodable {
    let name: String
    let engine = "fenny-whisper-mlx"
    let model: String
    let language: String
    let prompt: String?
    let prompt_tokens: Int
    let fallback: Bool
    let subset: String
    let wall_total_sec: Double
    let audio_total_sec: Double
    let proc_total_sec: Double
    let peak_rss_mb: Double
    let load_warmup_sec: Double
    let note: String
}

struct EvalOutput: Encodable {
    let meta: EvalMeta
    let items: [EvalItem]
}

func evaluate(flags: Flags) async throws {
    let manifests = flags.positional.dropFirst()
    guard !manifests.isEmpty, let name = flags.values["name"] else { stderr(usage); exit(2) }
    let language = DictationLanguage(rawValue: flags.values["lang"] ?? "auto") ?? .auto
    let outDir = URL(fileURLWithPath: flags.values["out-dir"] ?? "bench-results")
    let limit = Int(flags.values["limit"] ?? "") ?? Int.max
    let quiet = flags.switches.contains("quiet")

    let options = makeOptions(flags)
    let (terms, vocabLabel) = try vocabulary(flags)
    let context = DictationContext(language: language, languages: language == .auto ? DictationLanguage.supported : [],
                                   vocabulary: terms)

    let transcriber = MLXWhisperTranscriber(options: options)
    let tLoad = Date()
    try await transcriber.prepare(progress: progressPrinter("preparing"))
    let loadWarmup = Date().timeIntervalSince(tLoad)
    stderr("")
    stderr("run \(name): model \(options.modelDirectory?.path ?? options.modelID) · lang \(language.rawValue) · vocab \(vocabLabel) (\(terms.count) terms, cap \(options.maxPromptTokens)) · fallback \(options.temperatureFallback)")

    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]

    for manifestPath in manifests {
        let data = try Data(contentsOf: URL(fileURLWithPath: manifestPath))
        var manifest = try JSONDecoder().decode([ManifestItem].self, from: data)
        if manifest.count > limit { manifest = Array(manifest.prefix(limit)) }
        guard let first = manifest.first else { continue }
        let subset = first.subset ?? URL(fileURLWithPath: manifestPath).deletingLastPathComponent().lastPathComponent

        var items: [EvalItem] = []
        var audioTotal = 0.0
        var promptTokens = 0
        let wall0 = Date()
        for (i, m) in manifest.enumerated() {
            let audio = try AudioFileLoader.load(URL(fileURLWithPath: m.audio))
            audioTotal += audio.duration
            let result = try await transcriber.transcribe(audio, context: context)
            let d = await transcriber.lastDiagnostics
            promptTokens = max(promptTokens, d.promptTokens)
            items.append(EvalItem(
                id: m.id, hyp: result.text, sec: result.processingTime, lang: result.detectedLanguage, raw: d.rawText,
                prompt_tokens: d.promptTokens, avg_logprob: d.avgLogprob, compression_ratio: d.compressionRatio,
                no_speech_prob: d.noSpeechProb, temperature: d.temperature, candidates: d.candidates, tokens: d.tokens,
                mel_sec: d.melTime, encode_sec: d.encodeTime, decode_sec: d.decodeTime,
                trimmed_lead_sec: d.trimmedLeading, trimmed_trail_sec: d.trimmedTrailing))
            if !quiet {
                let flag = d.rawText != result.text ? " [filtered: \(d.rawText)]" : ""
                let temp = d.temperature > 0 ? String(format: " T=%.1f", d.temperature) : ""
                stderr(String(format: "[%@ %3d/%d] %5.2fs %@ %@%@%@", subset, i + 1, manifest.count, result.processingTime, result.detectedLanguage ?? "?", result.text, temp, flag))
            } else {
                stderr("\r\(subset) \(i + 1)/\(manifest.count)   ", newline: false)
            }
        }
        if quiet { stderr("") }
        let wall = Date().timeIntervalSince(wall0)
        let secs = items.map(\.sec).reduce(0, +)

        let dir = outDir.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let meta = EvalMeta(
            name: name, model: options.modelDirectory?.path ?? options.modelID, language: language.rawValue,
            prompt: terms.isEmpty ? nil : vocabLabel, prompt_tokens: promptTokens, fallback: options.temperatureFallback,
            subset: subset, wall_total_sec: wall, audio_total_sec: audioTotal, proc_total_sec: secs,
            peak_rss_mb: peakMemoryMB(), load_warmup_sec: loadWarmup,
            note: "hyp = MLXWhisperTranscriber output (after WhisperOutputFilter); per-item sec = transcribe() wall time")
        try encoder.encode(EvalOutput(meta: meta, items: items)).write(to: dir.appending(path: "\(subset).json"))

        let enc = items.map(\.encode_sec).reduce(0, +)
        let dec = items.map(\.decode_sec).reduce(0, +)
        let retries = items.map { $0.candidates - 1 }.reduce(0, +)
        let filtered = items.filter { $0.raw != $0.hyp }.count
        let sorted = items.map(\.sec).sorted()
        let median = sorted.isEmpty ? 0 : sorted[sorted.count / 2]
        let p90 = sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.9))]
        stderr(String(format: "%@: %d clips, audio %.0fs, transcribe %.1fs (RTF %.3f; encode %.1fs, decode %.1fs, %d retries, %d filtered), median %.2fs p90 %.2fs, wall %.0fs, peak RSS %.0f MB",
                      subset, items.count, audioTotal, secs, secs / max(audioTotal, 0.001), enc, dec, retries, filtered, median, p90, wall, peakMemoryMB()))
    }
}

// MARK: stream (transcribe while recording, simulated in real time)

/// `stream <file.wav>`: plays the file as if it were being recorded right now — the audio "arrives" at real-time
/// speed, and every `--poll` seconds the recording so far is handed to `prefetch` exactly as DictationController
/// does — then measures the time from the end of the audio to the final text. `--mode oneshot` instead
/// transcribes the whole file at once (today's behaviour when combined with `--off`). Prints one line per run and,
/// with `--text-out f`, writes the final text of the last run to `f` (synthetic benchmark audio only).
func stream(flags: Flags) async throws {
    guard flags.positional.count >= 2 else { stderr(usage); exit(2) }
    let audio = try AudioFileLoader.load(URL(fileURLWithPath: flags.positional[1]))
    let language = DictationLanguage(rawValue: flags.values["lang"] ?? "auto") ?? .auto
    let (terms, _) = try vocabulary(flags)
    let repeats = max(1, Int(flags.values["repeat"] ?? "1") ?? 1)
    let poll = Double(flags.values["poll"] ?? "0.5") ?? 0.5
    let gap = Double(flags.values["gap"] ?? "1") ?? 1  // idle seconds before each run
    let mode = flags.values["mode"] ?? "incremental"
    var options = makeOptions(flags)
    if flags.switches.contains("off") { options.transcribeWhileRecording = false }

    let transcriber = MLXWhisperTranscriber(options: options)
    try await transcriber.prepare { _ in }
    let context = DictationContext(language: language, languages: language == .auto ? DictationLanguage.supported : [],
                                   vocabulary: terms)
    let samples = audio.samples
    var latencies: [Double] = []
    var lastText = ""
    for run in 1...repeats {
        // A pause between runs, like the gap between two dictations (the GPU goes idle).
        try await Task.sleep(for: .seconds(gap))
        var prefetchCalls = 0
        let endOfAudio: ContinuousClock.Instant
        let clock = ContinuousClock()
        if mode == "oneshot" {
            endOfAudio = clock.now
        } else {
            let t0 = clock.now
            // The recording ends (the key is released) when its last sample has "arrived".
            endOfAudio = t0 + .seconds(audio.duration)
            var needed = 1
            var tick = t0
            while true {
                tick = min(tick + .seconds(poll), endOfAudio)
                try await Task.sleep(until: tick, clock: clock)
                if tick >= endOfAudio { break }
                let count = min(samples.count, Int((clock.now - t0).seconds * AudioBuffer.sampleRate))
                guard count >= needed else { continue }
                prefetchCalls += 1
                guard let next = await transcriber.prefetch(AudioBuffer(samples: Array(samples[0..<count])),
                                                            context: context, session: run) else { needed = .max; continue }
                needed = max(next, count + 1)
            }
        }
        let result = try await transcriber.transcribe(audio, context: context)
        let latency = (clock.now - endOfAudio).seconds
        await transcriber.discardPrefetch(session: run)
        let d = await transcriber.lastDiagnostics
        latencies.append(latency)
        lastText = result.text
        print(String(format: "run %d: %@ audio %.1f s · end→text %.3f s · windows %d (ready %d) · encode %.3f s · decode %.3f s · prefetch calls %d · lang %@",
                     run, mode, audio.duration, latency, d.windows, d.prefetchedWindows, d.encodeTime, d.decodeTime,
                     prefetchCalls, result.detectedLanguage ?? "?"))
    }
    let sorted = latencies.sorted()
    print(String(format: "median end→text %.3f s (min %.3f, max %.3f, n %d)", sorted[sorted.count / 2], sorted.first!, sorted.last!, sorted.count))
    if let path = flags.values["text-out"] {
        try lastText.write(toFile: path, atomically: true, encoding: .utf8)
    }
}

extension Duration {
    var seconds: Double {
        let (s, attos) = components
        return Double(s) + Double(attos) / 1e18
    }
}

/// probe <file.wav> <out-prefix>: writes <prefix>.features.bin (float32 [1500*1280]) and prints the prompt ids
/// and the top-10 first-step logits, for numeric comparison with mlx-whisper.
func probe(flags: Flags) async throws {
    guard flags.positional.count >= 3 else { stderr(usage); exit(2) }
    let audio = try AudioFileLoader.load(URL(fileURLWithPath: flags.positional[1]))
    let options = makeOptions(flags)
    let transcriber = MLXWhisperTranscriber(options: options)
    try await transcriber.prepare { _ in }
    let tokenizer = try WhisperTokenizer.multilingual(numLanguages: 100)
    var prompt: [Int] = []
    if let custom = options.customPrompt { prompt = tokenizer.encode(" " + custom.trimmingCharacters(in: .whitespacesAndNewlines)) }
    let language = flags.values["lang"] ?? "ru"
    let r = try await transcriber.probe(audio, promptTokens: prompt, language: language)
    let data = r.features.withUnsafeBufferPointer { Data(buffer: $0) }
    try data.write(to: URL(fileURLWithPath: flags.positional[2] + ".features.bin"))
    print("initial tokens (\(r.initialTokens.count)): \(r.initialTokens)")
    print("top logits: " + r.topLogits.map { "\($0.0)=\(String(format: "%.3f", $0.1))" }.joined(separator: " "))
}

func dumpTokens(flags: Flags) throws {
    guard flags.positional.count >= 2 else { stderr(usage); exit(2) }
    let tokenizer = try WhisperTokenizer.multilingual(numLanguages: 100)
    let text = flags.positional[1]
    let ids = tokenizer.encode(text)
    print("\(ids.count) tokens: \(ids)")
    print("roundtrip: \(tokenizer.decode(ids) == text ? "ok" : "MISMATCH → \(tokenizer.decode(ids))")")
    print("sot \(tokenizer.sot) eot \(tokenizer.eot) sot_prev \(tokenizer.sotPrev) no_speech \(tokenizer.noSpeech) no_ts \(tokenizer.noTimestamps) ts_begin \(tokenizer.timestampBegin) ru \(tokenizer.languageToken("ru") ?? -1) en \(tokenizer.languageToken("en") ?? -1)")
    print("non-speech (\(tokenizer.nonSpeechTokens.count)): \(tokenizer.nonSpeechTokens)")
}

func dumpMel(flags: Flags) throws {
    guard flags.positional.count >= 3 else { stderr(usage); exit(2) }
    let audio = try AudioFileLoader.load(URL(fileURLWithPath: flags.positional[1]))
    let filters = try WhisperAudio.melFilters(nMels: 128)
    let mel = WhisperAudio.logMelSpectrogram(audio.samples, filters: filters, padding: WhisperAudio.nSamples)
    let floats = mel.asArray(Float.self)
    let data = floats.withUnsafeBufferPointer { Data(buffer: $0) }
    try data.write(to: URL(fileURLWithPath: flags.positional[2]))
    print("mel \(mel.shape) → \(flags.positional[2]) (\(audio.samples.count) samples)")
}

/// Longest voiced run per file (`VoicingDetector`): what the output filter checks before dropping a stock phrase.
func dumpVoicing(flags: Flags) throws {
    for path in flags.positional.dropFirst() {
        let audio = try AudioFileLoader.load(URL(fileURLWithPath: path))
        let t0 = Date()
        let run = VoicingDetector.longestVoicedRun(audio.samples)
        let voice = run >= VoicingDetector.Parameters().minRunFrames
        print(String(format: "%@  audio %.2f s · longest voiced run %d frames · %@ · %.0f ms", (path as NSString).lastPathComponent,
                     audio.duration, run, voice ? "voice" : "no voice", Date().timeIntervalSince(t0) * 1000))
    }
}

let args = CommandLine.arguments.dropFirst()
guard let command = args.first else { stderr(usage); exit(2) }
let flags = Flags(args)
let manager = flags.values["models-root"].map { MLXWhisperModelManager(rootDirectory: URL(fileURLWithPath: $0, isDirectory: true)) }
    ?? MLXWhisperModelManager()

do {
    switch command {
    case "list":
        listModels(manager)
    case "download":
        let id = flags.positional.count > 1 ? flags.positional[1] : MLXWhisperModelManager.defaultModelID
        stderr("Downloading \(id) → \(manager.directory(for: id).path)")
        let t0 = Date()
        try await manager.download(id, progress: progressPrinter("↓"))
        stderr("")
        print("Done: \(fmtBytes(manager.sizeOnDisk(id))) in \(fmt(Date().timeIntervalSince(t0)))")
    case "delete":
        guard flags.positional.count > 1 else { stderr(usage); exit(2) }
        try manager.delete(flags.positional[1])
        print("Deleted: \(flags.positional[1])")
    case "import":
        guard flags.positional.count > 1 else { stderr(usage); exit(2) }
        let id = flags.positional.count > 2 ? flags.positional[2] : MLXWhisperModelManager.defaultModelID
        let dir = try manager.importSnapshot(from: URL(fileURLWithPath: flags.positional[1]), as: id)
        print("Imported \(id) → \(dir.path) (\(fmtBytes(manager.sizeOnDisk(id))))")
    case "transcribe":
        try await transcribe(flags: flags)
    case "eval":
        try await evaluate(flags: flags)
    case "stream":
        try await stream(flags: flags)
    case "tokens":
        try dumpTokens(flags: flags)
    case "probe":
        try await probe(flags: flags)
    case "mel":
        try dumpMel(flags: flags)
    case "voicing":
        try dumpVoicing(flags: flags)
    default:
        stderr(usage)
        exit(2)
    }
} catch {
    stderr("Error: \(error.localizedDescription)")
    exit(1)
}
