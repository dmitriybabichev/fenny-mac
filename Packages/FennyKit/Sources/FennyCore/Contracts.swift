import Foundation

// Shared contracts between modules. Change only with care: every module builds on these.

/// Mono Float32 PCM at 16 kHz — the only audio format passed between modules.
public struct AudioBuffer: Sendable {
    public static let sampleRate: Double = 16_000
    public var samples: [Float]
    public init(samples: [Float]) { self.samples = samples }
    public var duration: TimeInterval { Double(samples.count) / Self.sampleRate }
}

public enum DictationLanguage: String, Codable, Sendable, CaseIterable {
    case auto, ru, en
    // Added with «Мои языки» (multi-language dictation). Raw values are Whisper's language codes.
    case es, de, fr, pt

    /// Languages a user can pick for dictation, in display order. `.auto` is a legacy single-choice value.
    public static let supported: [DictationLanguage] = [.en, .es, .de, .fr, .pt, .ru]
}

/// Context handed to the recognizer and cleaners for one utterance.
public struct DictationContext: Sendable {
    public var language: DictationLanguage
    /// The user's dictation languages («Мои языки»). One → forced; several → detected among them.
    /// Empty → legacy behaviour from `language` (`.auto` = Russian or English).
    public var languages: [DictationLanguage] = []
    /// User dictionary terms in canonical spelling (e.g. "Kubernetes", "useEffect").
    public var vocabulary: [String]
    /// Bundle id of the app that will receive the text (for future per-app styles).
    public var targetAppBundleID: String?
    public init(language: DictationLanguage = .auto, languages: [DictationLanguage] = [], vocabulary: [String] = [],
                targetAppBundleID: String? = nil) {
        self.language = language
        self.languages = languages
        self.vocabulary = vocabulary
        self.targetAppBundleID = targetAppBundleID
    }
}

public struct Transcription: Sendable, Equatable {
    public var text: String
    public var detectedLanguage: String?
    public var processingTime: TimeInterval
    /// Diagnostic labels for the log: why text is empty or was shortened (silence gate, no-speech
    /// window, output-filter rule, token budget…). Never contains recognized text.
    public var notes: [String]
    public init(text: String, detectedLanguage: String? = nil, processingTime: TimeInterval = 0, notes: [String] = []) {
        self.text = text
        self.detectedLanguage = detectedLanguage
        self.processingTime = processingTime
        self.notes = notes
    }
}

/// Speech → raw text. Implementations must be fully local.
public protocol Transcriber: Sendable {
    /// True once the model is loaded and `transcribe` can run without downloads.
    var isReady: Bool { get async }
    /// Load an installed model. Must not download anything: downloads are explicit user actions
    /// handled by the model manager. Reports progress 0...1.
    func prepare(progress: @escaping @Sendable (Double) -> Void) async throws
    func transcribe(_ audio: AudioBuffer, context: DictationContext) async throws -> Transcription
}

/// Optional for a `Transcriber`: starts work on a recording while it is still going on, so that only its
/// tail is left at release. Work done here only makes the later `transcribe(_:context:)` of the finished
/// recording faster — it must never change its result. Results stay in memory, are never logged, and go
/// away with `discardPrefetch(session:)` or once `transcribe` has used them.
public protocol IncrementalTranscribing: Sendable {
    /// `audio` = everything recorded so far in recording `session` (each call gets a longer prefix of the
    /// same recording). Returns the sample count at which calling again can do more, or nil to stop asking.
    func prefetch(_ audio: AudioBuffer, context: DictationContext, session: Int) async -> Int?
    /// Drops whatever was prefetched for `session` and stops its work that has not started yet.
    func discardPrefetch(session: Int) async
}

/// Raw text → cleaned text. Must never add meaning; see FidelityGuard.
public protocol TextCleaner: Sendable {
    func clean(_ text: String, context: DictationContext) async throws -> String
}

/// Delivers final text to the focused app.
@MainActor
public protocol TextInserting {
    func insert(_ text: String) async throws
}

/// Records microphone audio between start() and stop().
@MainActor
public protocol AudioRecording: AnyObject {
    /// Normalized RMS level 0...1, updated ~30 times/s while recording.
    var onLevel: ((Float) -> Void)? { get set }
    func start() throws
    func stop() -> AudioBuffer
    func cancel()
}

/// Optional for an `AudioRecording`: the audio of the recording in progress, without stopping it.
@MainActor
public protocol AudioSnapshotting: AnyObject {
    /// Samples captured so far in the current recording (0 when not recording).
    var capturedSampleCount: Int { get }
    /// A copy of the samples captured so far (memory only); the recording goes on.
    func snapshot() -> AudioBuffer
}

public enum DictationState: Equatable, Sendable {
    case idle
    case recording(locked: Bool)
    case transcribing
    case cleaning
    case inserting
    case error(String)
    /// A recording was cancelled (Esc) but its audio is still held in memory: the HUD offers
    /// «Вернуть» for a few seconds. Never written to disk. Returns to `.idle` on its own.
    case cancelled
}
