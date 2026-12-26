import Foundation

/// One finished dictation, as emitted by `DictationController` and stored by `HistoryStore`.
public struct DictationRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var date: Date
    public var rawText: String
    public var cleanedText: String
    public var targetAppBundleID: String?
    public var audioDuration: TimeInterval
    public var transcriptionDuration: TimeInterval
    public var cleaningDuration: TimeInterval
    public var insertionDuration: TimeInterval
    /// `CleaningResult.pathLabel` when the cleaner was a `CleaningPipeline`.
    public var cleaningPath: String?
    /// False when the text could not be pasted (focus moved to another app, secure input, …) and was
    /// left on the clipboard instead.
    public var inserted: Bool
    /// Language Whisper detected ("ru", "en", …), if it reported one.
    public var detectedLanguage: String?

    public init(id: UUID = UUID(), date: Date = Date(), rawText: String, cleanedText: String,
                targetAppBundleID: String? = nil, audioDuration: TimeInterval = 0,
                transcriptionDuration: TimeInterval = 0, cleaningDuration: TimeInterval = 0,
                insertionDuration: TimeInterval = 0, cleaningPath: String? = nil, inserted: Bool = true,
                detectedLanguage: String? = nil) {
        self.id = id
        self.date = date
        self.rawText = rawText
        self.cleanedText = cleanedText
        self.targetAppBundleID = targetAppBundleID
        self.audioDuration = audioDuration
        self.transcriptionDuration = transcriptionDuration
        self.cleaningDuration = cleaningDuration
        self.insertionDuration = insertionDuration
        self.cleaningPath = cleaningPath
        self.inserted = inserted
        self.detectedLanguage = detectedLanguage
    }

    private enum CodingKeys: String, CodingKey {
        case id, date, rawText, cleanedText, targetAppBundleID, audioDuration, transcriptionDuration,
             cleaningDuration, insertionDuration, cleaningPath, inserted, detectedLanguage
    }

    /// Histories written before `inserted` existed decode with `inserted = true`.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        date = try c.decode(Date.self, forKey: .date)
        rawText = try c.decode(String.self, forKey: .rawText)
        cleanedText = try c.decode(String.self, forKey: .cleanedText)
        targetAppBundleID = try c.decodeIfPresent(String.self, forKey: .targetAppBundleID)
        audioDuration = try c.decodeIfPresent(TimeInterval.self, forKey: .audioDuration) ?? 0
        transcriptionDuration = try c.decodeIfPresent(TimeInterval.self, forKey: .transcriptionDuration) ?? 0
        cleaningDuration = try c.decodeIfPresent(TimeInterval.self, forKey: .cleaningDuration) ?? 0
        insertionDuration = try c.decodeIfPresent(TimeInterval.self, forKey: .insertionDuration) ?? 0
        cleaningPath = try c.decodeIfPresent(String.self, forKey: .cleaningPath)
        inserted = try c.decodeIfPresent(Bool.self, forKey: .inserted) ?? true
        detectedLanguage = try c.decodeIfPresent(String.self, forKey: .detectedLanguage)
    }
}
