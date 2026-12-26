import Foundation

/// Per-day dictation counters for «Статистика»:
/// `~/Library/Application Support/Fenny/Insights/days.json` (0600). Counts and sums only.
///
/// Not part of the telemetry queue and never sent: the telemetry toggle neither enables nor clears
/// it. `reset()` («Сбросить статистику») deletes the file.
@MainActor
public final class InsightsStore {
    /// Ten years of days; each is a few hundred bytes.
    public static let maxDays = 3_660

    public static var defaultDirectory: URL {
        FennyPaths.applicationSupport.appending(path: "Insights", directoryHint: .isDirectory)
    }

    public let directory: URL
    /// Oldest first.
    public private(set) var days: [InsightsDay]
    private let calendar: Calendar

    public var fileURL: URL { directory.appending(component: "days.json") }

    public init(directory: URL = InsightsStore.defaultDirectory, calendar: Calendar = .current) {
        self.directory = directory
        self.calendar = calendar
        days = (JSONFile.read([InsightsDay].self, from: directory.appending(component: "days.json")) ?? [])
            .sorted { $0.date < $1.date }
    }

    /// Counts one dictation that produced text. The text is only looked at here (word count,
    /// script) and is not kept.
    public func recordDictation(text: String, detectedLanguage: String?, speechSeconds: Double,
                                handsFree: Bool, now: Date = Date()) {
        let key = DayKey.string(now, calendar: calendar)
        var day: InsightsDay
        let index = days.lastIndex { $0.date == key }
        day = index.map { days[$0] } ?? InsightsDay(date: key)
        day.dictations += 1
        day.words += TelemetryMath.wordCount(text)
        day.speechSeconds += max(0, speechSeconds)
        if handsFree { day.handsFree += 1 } else { day.hold += 1 }
        day.languages[InsightsLanguage.code(text: text, detectedLanguage: detectedLanguage), default: 0] += 1
        let hour = calendar.component(.hour, from: now)
        if day.hours.indices.contains(hour) { day.hours[hour] += 1 }
        if let index {
            days[index] = day
        } else {
            days.append(day)
            days.sort { $0.date < $1.date }
            if days.count > Self.maxDays { days.removeFirst(days.count - Self.maxDays) }
        }
        save()
    }

    public func summary(now: Date = Date()) -> InsightsSummary {
        InsightsSummary(days: days, now: now, calendar: calendar)
    }

    /// Replaces everything (sample data for snapshots and the mock backend).
    public func replaceAll(_ newDays: [InsightsDay]) {
        days = newDays.sorted { $0.date < $1.date }
        save()
    }

    /// «Сбросить статистику».
    public func reset() {
        days = []
        try? FileManager.default.removeItem(at: directory)
    }

    private func save() {
        try? JSONFile.write(days, to: fileURL)
    }
}
