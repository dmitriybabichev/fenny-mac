import Foundation
import Observation

/// How long dictations stay in the history. `.off` keeps nothing (and deletes what was saved).
public enum HistoryRetention: String, Codable, CaseIterable, Sendable {
    case off, oneDay, twoDays, sevenDays, thirtyDays

    public static let `default`: HistoryRetention = .twoDays

    /// Maximum age of a record; nil for `.off` (nothing is kept at all).
    public var maxAge: TimeInterval? {
        switch self {
        case .off: nil
        case .oneDay: 86_400
        case .twoDays: 2 * 86_400
        case .sevenDays: 7 * 86_400
        case .thirtyDays: 30 * 86_400
        }
    }
}

/// Keeps the last `limit` dictations (newest first) in `history.json` inside the given directory,
/// and only for as long as `retention` allows. Local only (owner-only file permissions, excluded
/// from backups). Turning it off deletes what was already saved: "don't keep my text" means none of it.
@MainActor @Observable
public final class HistoryStore {
    public private(set) var records: [DictationRecord]
    public var retention: HistoryRetention = .default {
        didSet {
            guard retention != oldValue else { return }
            if retention == .off {
                if !records.isEmpty || FileManager.default.fileExists(atPath: fileURL.path) { clear() }
            } else {
                prune()
            }
        }
    }
    /// Kept for callers that think in on/off: off = `.off`, on = the default retention.
    public var isEnabled: Bool {
        get { retention != .off }
        set { if newValue != isEnabled { retention = newValue ? .default : .off } }
    }
    public let limit: Int
    public let fileURL: URL

    public init(directory: URL = FennyPaths.applicationSupport, limit: Int = 200,
                retention: HistoryRetention = .default, now: Date = Date()) {
        self.limit = limit
        self.fileURL = directory.appendingPathComponent("history.json")
        self.retention = retention
        let stored = JSONFile.read([DictationRecord].self, from: fileURL) ?? []
        self.records = Self.pruned(stored, retention: retention, limit: limit, now: now)
        if records.count != stored.count { persist() }
    }

    /// Records that may stay: newer than the retention window (future dates from a clock change
    /// count as new), newest first, at most `limit`.
    public nonisolated static func pruned(_ records: [DictationRecord], retention: HistoryRetention,
                                          limit: Int, now: Date) -> [DictationRecord] {
        guard let maxAge = retention.maxAge else { return [] }
        let cutoff = now.addingTimeInterval(-maxAge)
        return Array(records.filter { $0.date > cutoff }.prefix(limit))
    }

    public func add(_ record: DictationRecord, now: Date = Date()) {
        guard isEnabled else { return }
        records.insert(record, at: 0)
        records = Self.pruned(records, retention: retention, limit: limit, now: now)
        save()
    }

    /// Drops expired records. Cheap; safe to call on a timer. Returns true when something changed.
    @discardableResult
    public func prune(now: Date = Date()) -> Bool {
        let kept = Self.pruned(records, retention: retention, limit: limit, now: now)
        guard kept.count != records.count else { return false }
        records = kept
        persist()
        return true
    }

    public func remove(id: UUID) {
        records.removeAll { $0.id == id }
        save()
    }

    /// Writes the records, or removes the file once nothing is left.
    private func persist() {
        if records.isEmpty {
            try? FileManager.default.removeItem(at: fileURL)
        } else {
            save()
        }
    }

    private func save() {
        try? JSONFile.write(records, to: fileURL)
        var url = fileURL
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    public func clear() {
        records = []
        try? FileManager.default.removeItem(at: fileURL)
    }
}
