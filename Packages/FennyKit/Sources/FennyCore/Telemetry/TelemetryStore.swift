import Foundation

/// Local queue for the usage statistics: today's counters, finished days and crash reports that
/// have not been sent yet. `~/Library/Application Support/Fenny/Telemetry/queue.json` (0600).
///
/// The app records into it only while "Помогать улучшать Fenny" is on, and calls `reset()` when
/// it is turned off. Everything is capped so a queue that can never be sent (no endpoint
/// configured, always offline) stays small.
@MainActor
public final class TelemetryStore {
    public struct State: Codable, Sendable, Equatable {
        public var installID: UUID = UUID()
        public var today: DailyUsage?
        public var pendingDays: [DaySummary] = []
        public var pendingCrashes: [CrashEntry] = []
        public var lastSentAt: Date?
        public var lastAttemptAt: Date?
        public init() {}
    }

    public static let maxPendingDays = 30
    public static let maxPendingCrashes = 3
    /// Successful sends are at least this far apart.
    public static let sendInterval: TimeInterval = 24 * 60 * 60
    /// After a failed attempt, wait this long before the next one.
    public static let retryInterval: TimeInterval = 60 * 60

    public static var defaultDirectory: URL {
        FennyPaths.applicationSupport.appending(path: "Telemetry", directoryHint: .isDirectory)
    }

    public let directory: URL
    public private(set) var state: State
    private let calendar: Calendar

    public var queueURL: URL { directory.appending(component: "queue.json") }
    public var lastPayloadURL: URL { directory.appending(component: "last-payload.json") }

    public init(directory: URL = TelemetryStore.defaultDirectory, calendar: Calendar = .current) {
        self.directory = directory
        self.calendar = calendar
        state = JSONFile.read(State.self, from: directory.appending(component: "queue.json")) ?? State()
    }

    // MARK: Recording

    public func recordDictation(words: Int, speechSeconds: Double, handsFree: Bool, language: String?,
                                latencySeconds: Double, now: Date = Date()) {
        mutateToday(now) { day in
            day.dictations += 1
            day.words += words
            day.speechSeconds += max(0, speechSeconds)
            if handsFree { day.handsFree += 1 } else { day.hold += 1 }
            switch TelemetryMath.languageBucket(language) {
            case "ru": day.languageRU += 1
            case "en": day.languageEN += 1
            case "other": day.languageOther += 1
            case let code: day.languageMore = (day.languageMore ?? [:]).merging([code: 1], uniquingKeysWith: +)
            }
            if day.latenciesMs.count < DailyUsage.maxLatencySamples {
                day.latenciesMs.append(Int((max(0, latencySeconds) * 1000).rounded()))
            }
        }
    }

    public func recordCancel(now: Date = Date()) {
        mutateToday(now) { $0.cancels += 1 }
    }

    public func recordError(_ code: String, now: Date = Date()) {
        mutateToday(now) { day in
            // Bounded: a flood of distinct codes can't grow the file without limit.
            guard day.errors[code] != nil || day.errors.count < 50 else { return }
            day.errors[code, default: 0] += 1
        }
    }

    public func addCrash(_ entry: CrashEntry) {
        guard !state.pendingCrashes.contains(where: { $0.fileName == entry.fileName }) else { return }
        state.pendingCrashes.append(entry)
        if state.pendingCrashes.count > Self.maxPendingCrashes {
            state.pendingCrashes.removeFirst(state.pendingCrashes.count - Self.maxPendingCrashes)
        }
        save()
    }

    /// Moves a finished day (any day before `now`'s) into the pending list.
    public func rollOver(now: Date = Date()) {
        guard let today = state.today, today.date != dayString(now) else { return }
        state.pendingDays.append(today.summary)
        state.today = nil
        if state.pendingDays.count > Self.maxPendingDays {
            state.pendingDays.removeFirst(state.pendingDays.count - Self.maxPendingDays)
        }
        save()
    }

    private func mutateToday(_ now: Date, _ change: (inout DailyUsage) -> Void) {
        rollOver(now: now)
        var day = state.today ?? DailyUsage(date: dayString(now))
        change(&day)
        state.today = day
        save()
    }

    // MARK: Sending

    public var hasPendingData: Bool { !state.pendingDays.isEmpty || !state.pendingCrashes.isEmpty }

    /// Pure policy: sends at most once a day, retries hourly after a failure, never without data.
    public static func shouldSend(state: State, now: Date) -> Bool {
        guard !state.pendingDays.isEmpty || !state.pendingCrashes.isEmpty else { return false }
        if let sent = state.lastSentAt, now.timeIntervalSince(sent) < sendInterval { return false }
        if let attempt = state.lastAttemptAt, now.timeIntervalSince(attempt) < retryInterval,
           attempt > (state.lastSentAt ?? .distantPast) { return false }
        return true
    }

    public func shouldSend(now: Date = Date()) -> Bool {
        rollOver(now: now)
        return Self.shouldSend(state: state, now: now)
    }

    /// What the next send would contain (nil when there is nothing). Today is never included:
    /// only finished days are reported.
    public func makePayload(context: TelemetryContext, now: Date = Date()) -> TelemetryPayload? {
        rollOver(now: now)
        guard hasPendingData else { return nil }
        return preview(context: context, now: now)
    }

    /// Same shape as `makePayload`, also when the queue is empty — for "what is sent" in Settings.
    public func preview(context: TelemetryContext, now: Date = Date()) -> TelemetryPayload {
        TelemetryPayload(
            schema: TelemetryPayload.currentSchema, installID: state.installID.uuidString.lowercased(),
            sentAt: now, appVersion: context.appVersion, appBuild: context.appBuild,
            macOSMajor: context.macOSMajor, chipFamily: context.chipFamily,
            interfaceLanguage: context.interfaceLanguage, modelID: context.modelID,
            days: state.pendingDays, crashes: state.pendingCrashes)
    }

    public func markAttempt(now: Date = Date()) {
        state.lastAttemptAt = now
        save()
    }

    /// The server accepted `payload`: drop what it carried and keep a copy for Settings.
    public func markSent(_ payload: TelemetryPayload, now: Date = Date()) {
        let sentDays = Set(payload.days.map(\.date))
        let sentCrashes = Set(payload.crashes.map(\.fileName))
        state.pendingDays.removeAll { sentDays.contains($0.date) }
        state.pendingCrashes.removeAll { sentCrashes.contains($0.fileName) }
        state.lastSentAt = now
        state.lastAttemptAt = now
        save()
        if let data = try? payload.encoded() {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            FileManager.default.createFile(atPath: lastPayloadURL.path, contents: data,
                                           attributes: [.posixPermissions: 0o600])
        }
    }

    /// The last payload the server accepted, as sent.
    public func lastSentPayload() -> String? {
        guard let data = try? Data(contentsOf: lastPayloadURL) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: Identity and consent

    /// A new random install id. Data sent before can no longer be linked to what follows.
    public func regenerateInstallID() {
        state.installID = UUID()
        save()
    }

    /// The user turned statistics off: forget everything that was collected or sent.
    public func reset() {
        state = State()
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: Persistence

    private func save() {
        try? JSONFile.write(state, to: queueURL)
    }

    func dayString(_ date: Date) -> String {
        DayKey.string(date, calendar: calendar)
    }
}
