import Foundation

// Usage statistics («Помогать улучшать Fenny»; asked during setup with «Да» preselected, can be turned off).
// Only per-day aggregates leave the Mac: counts, sums and two latency percentiles. No text, no audio, no app names, no
// window titles, no file paths. The wire format is documented in docs/telemetry.md — change both
// together and bump `TelemetryPayload.currentSchema`.

/// One day's counters while the day is still running. Lives only on this Mac.
public struct DailyUsage: Codable, Sendable, Equatable {
    /// Local calendar day, `yyyy-MM-dd`.
    public var date: String
    public var dictations = 0
    public var words = 0
    public var speechSeconds: Double = 0
    public var hold = 0
    public var handsFree = 0
    public var cancels = 0
    /// Stable error codes (`ErrorCode.code(for:)`) → count.
    public var errors: [String: Int] = [:]
    public var languageRU = 0
    public var languageEN = 0
    public var languageOther = 0
    /// es / de / fr / pt counts (added with «Мои языки»; optional so older queue files still decode).
    public var languageMore: [String: Int]? = nil
    /// Per-dictation latency (key released → text inserted), kept locally only to compute the
    /// percentiles. Capped.
    public var latenciesMs: [Int] = []

    public static let maxLatencySamples = 2_000

    public init(date: String) { self.date = date }

    public var summary: DaySummary {
        DaySummary(
            date: date, dictations: dictations, words: words,
            speechSeconds: (speechSeconds * 10).rounded() / 10,
            hold: hold, handsFree: handsFree, cancels: cancels, errors: errors,
            languages: .init(ru: languageRU, en: languageEN, other: languageOther,
                             es: languageMore?["es"] ?? 0, de: languageMore?["de"] ?? 0,
                             fr: languageMore?["fr"] ?? 0, pt: languageMore?["pt"] ?? 0),
            latencyMs: latenciesMs.isEmpty ? nil : .init(
                median: TelemetryMath.percentile(latenciesMs, 0.5),
                p90: TelemetryMath.percentile(latenciesMs, 0.9))
        )
    }
}

/// What is sent for one finished day.
public struct DaySummary: Codable, Sendable, Equatable {
    public struct Languages: Codable, Sendable, Equatable {
        public var ru: Int
        public var en: Int
        /// Detected languages Fenny doesn't support.
        public var other: Int
        // Schema 2 (optional so schema-1 payloads still decode).
        public var es: Int? = nil
        public var de: Int? = nil
        public var fr: Int? = nil
        public var pt: Int? = nil
    }

    public struct Latency: Codable, Sendable, Equatable {
        public var median: Int
        public var p90: Int
    }

    public var date: String
    public var dictations: Int
    public var words: Int
    public var speechSeconds: Double
    public var hold: Int
    public var handsFree: Int
    public var cancels: Int
    public var errors: [String: Int]
    public var languages: Languages
    public var latencyMs: Latency?

    enum CodingKeys: String, CodingKey {
        case date, dictations, words, hold, cancels, errors, languages
        case speechSeconds = "speech_seconds"
        case handsFree = "hands_free"
        case latencyMs = "latency_ms"
    }
}

/// A crash report queued for automatic sending (already sanitized).
public struct CrashEntry: Codable, Sendable, Equatable {
    public var fileName: String
    public var capturedAt: Date
    public var report: String

    public init(fileName: String, capturedAt: Date, report: String) {
        self.fileName = fileName
        self.capturedAt = capturedAt
        self.report = report
    }

    enum CodingKeys: String, CodingKey {
        case report
        case fileName = "file_name"
        case capturedAt = "captured_at"
    }
}

/// Facts about this install that go with every payload.
public struct TelemetryContext: Sendable, Equatable {
    public var appVersion: String
    public var appBuild: String
    public var macOSMajor: Int
    public var chipFamily: String
    public var interfaceLanguage: String
    public var modelID: String

    public init(appVersion: String, appBuild: String, macOSMajor: Int, chipFamily: String,
                interfaceLanguage: String, modelID: String) {
        self.appVersion = appVersion
        self.appBuild = appBuild
        self.macOSMajor = macOSMajor
        self.chipFamily = chipFamily
        self.interfaceLanguage = interfaceLanguage
        self.modelID = modelID
    }
}

/// The JSON body of one `POST` (schema in docs/telemetry.md).
public struct TelemetryPayload: Codable, Sendable, Equatable {
    public static let currentSchema = 2

    public var schema: Int
    public var installID: String
    public var sentAt: Date
    public var appVersion: String
    public var appBuild: String
    public var macOSMajor: Int
    public var chipFamily: String
    public var interfaceLanguage: String
    public var modelID: String
    public var days: [DaySummary]
    public var crashes: [CrashEntry]

    enum CodingKeys: String, CodingKey {
        case schema, days, crashes
        case installID = "install_id"
        case sentAt = "sent_at"
        case appVersion = "app_version"
        case appBuild = "app_build"
        case macOSMajor = "macos_major"
        case chipFamily = "chip_family"
        case interfaceLanguage = "interface_language"
        case modelID = "model_id"
    }

    /// The exact bytes that are sent (and shown in Settings): sorted keys, ISO-8601 dates.
    public func encoded(pretty: Bool = true) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }
}

// MARK: - Helpers

public enum TelemetryMath {
    /// Nearest-rank percentile; 0 for an empty list.
    public static func percentile(_ values: [Int], _ p: Double) -> Int {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let rank = Int((p * Double(sorted.count)).rounded(.up))
        return sorted[min(max(rank, 1), sorted.count) - 1]
    }

    /// Words in a dictation (counted locally; the text itself is never kept by telemetry).
    public static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).filter { token in
            token.contains { $0.isLetter || $0.isNumber }
        }.count
    }

    /// Whisper's language code → the bucket that is reported: a supported language or "other".
    public static func languageBucket(_ code: String?) -> String {
        switch code?.lowercased() {
        case "ru": "ru"
        case "en": "en"
        case "es": "es"
        case "de": "de"
        case "fr": "fr"
        case "pt": "pt"
        default: "other"
        }
    }
}

public enum TelemetryEnvironment {
    /// `machdep.cpu.brand_string` ("Apple M2 Pro") → "M2". Variants (Pro/Max/Ultra) are dropped
    /// on purpose: the family is enough to judge speed, and a coarser value identifies less.
    public static func chipFamily(fromBrand brand: String?) -> String {
        guard let brand else { return "unknown" }
        for token in brand.split(separator: " ") where token.count >= 2 {
            if token.first == "M", token.dropFirst().allSatisfy(\.isNumber) { return String(token) }
        }
        return brand.contains("Intel") ? "Intel" : "unknown"
    }
}

/// `FENNY_TELEMETRY_URL` from Info.plist. Anything that is not a real https URL means "not
/// configured": then nothing is counted or sent.
public enum TelemetryEndpoint {
    public static func url(from raw: String?) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              !raw.contains("$("), let url = URL(string: raw), url.scheme?.lowercased() == "https",
              let host = url.host(), !host.isEmpty else { return nil }
        let lowered = raw.lowercased()
        let placeholders = ["example.com", "example.org", "placeholder", "todo", "localhost"]
        guard !placeholders.contains(where: lowered.contains) else { return nil }
        return url
    }
}

/// A short, stable code for an error — its type and case, never its message (messages can carry
/// paths or other details). `MLXWhisperModelError.httpStatus(404, url)` → "MLXWhisperModelError.httpStatus".
public enum ErrorCode {
    public static func code(for error: any Error) -> String {
        if let url = error as? URLError { return "URLError.\(url.code.rawValue)" }
        if error is CancellationError { return "CancellationError" }
        if Swift.type(of: error) is NSError.Type {
            let ns = error as NSError
            return "\(ns.domain).\(ns.code)"
        }
        let type = String(describing: Swift.type(of: error))
        let mirror = Mirror(reflecting: error)
        if mirror.displayStyle == .enum {
            if let label = mirror.children.first?.label { return "\(type).\(label)" }
            let described = String(describing: error)
            // A payload-free case prints as its bare name.
            if !described.isEmpty, described.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) {
                return "\(type).\(described)"
            }
        }
        return type
    }
}
