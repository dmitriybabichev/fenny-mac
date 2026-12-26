import Foundation

// «Статистика»: the user's own dictation numbers, computed and kept only on this Mac.
//
// Stored as per-day aggregates (counts and sums) — never text, audio, app names or window titles.
// Independent of the telemetry («Помогать улучшать Fenny»): recorded whether that toggle is
// on or off, and never sent anywhere.

/// One local calendar day of dictation counters.
public struct InsightsDay: Codable, Sendable, Equatable {
    public static let hoursPerDay = 24

    /// Local calendar day, `yyyy-MM-dd`.
    public var date: String
    public var dictations = 0
    public var words = 0
    /// Recorded audio, seconds (what the user spent speaking, pauses included).
    public var speechSeconds: Double = 0
    public var hold = 0
    public var handsFree = 0
    /// Legacy counters (before «Мои языки»); read for old days, no longer written.
    public var russian = 0
    public var english = 0
    /// Russian speech with English terms in Latin script (or the other way round).
    public var mixed = 0
    /// Dictations per language: a Whisper code ("en", "es", …), "mixed" or "other" (`InsightsLanguage.code`).
    public var languages: [String: Int] = [:]
    /// Dictations started in each local hour 0…23.
    public var hours: [Int] = Array(repeating: 0, count: InsightsDay.hoursPerDay)

    public init(date: String) { self.date = date }

    // Tolerant decoding: a field added later must not wipe what was counted before.
    enum CodingKeys: String, CodingKey {
        case date, dictations, words, speechSeconds, hold, handsFree, russian, english, mixed, languages, hours
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = try c.decode(String.self, forKey: .date)
        dictations = try c.decodeIfPresent(Int.self, forKey: .dictations) ?? 0
        words = try c.decodeIfPresent(Int.self, forKey: .words) ?? 0
        speechSeconds = try c.decodeIfPresent(Double.self, forKey: .speechSeconds) ?? 0
        hold = try c.decodeIfPresent(Int.self, forKey: .hold) ?? 0
        handsFree = try c.decodeIfPresent(Int.self, forKey: .handsFree) ?? 0
        russian = try c.decodeIfPresent(Int.self, forKey: .russian) ?? 0
        english = try c.decodeIfPresent(Int.self, forKey: .english) ?? 0
        mixed = try c.decodeIfPresent(Int.self, forKey: .mixed) ?? 0
        languages = try c.decodeIfPresent([String: Int].self, forKey: .languages) ?? [:]
        let stored = try c.decodeIfPresent([Int].self, forKey: .hours) ?? []
        hours = (0..<Self.hoursPerDay).map { $0 < stored.count ? stored[$0] : 0 }
    }
}

/// Which language a dictation was in, as the insights count it.
public enum InsightsLanguage: String, Sendable, CaseIterable {
    case russian, english, mixed

    /// From the result text (counted in memory, never stored) and Whisper's detected language.
    /// Cyrillic and Latin words together → mixed; only one script → that language; neither (digits
    /// only) → the detected language, Russian by default.
    public static func classify(text: String, detectedLanguage: String?) -> InsightsLanguage {
        var cyrillic = 0
        var latin = 0
        for word in text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }) {
            var hasCyrillic = false
            var hasLatin = false
            for scalar in word.unicodeScalars where scalar.properties.isAlphabetic {
                switch scalar.value {
                case 0x0400...0x04FF: hasCyrillic = true
                case 0x41...0x5A, 0x61...0x7A, 0xC0...0x24F: hasLatin = true
                default: break
                }
            }
            if hasCyrillic { cyrillic += 1 }
            if hasLatin { latin += 1 }
        }
        switch (cyrillic > 0, latin > 0) {
        case (true, true): return .mixed
        case (true, false): return .russian
        case (false, true): return .english
        case (false, false): return detectedLanguage?.lowercased() == "en" ? .english : .russian
        }
    }

    /// The bucket a dictation counts in: "mixed" for Cyrillic and Latin words together (Russian with
    /// English terms), else the detected language when Fenny supports it ("other" when not), else
    /// the script ("ru" for Cyrillic, "en" otherwise).
    public static func code(text: String, detectedLanguage: String?) -> String {
        let script = classify(text: text, detectedLanguage: nil)
        if script == .mixed { return "mixed" }
        if let detected = detectedLanguage?.lowercased(), !detected.isEmpty {
            let supported = DictationLanguage(rawValue: detected).map { DictationLanguage.supported.contains($0) } ?? false
            return supported ? detected : "other"
        }
        let hasCyrillic = text.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
        return hasCyrillic ? "ru" : "en"
    }
}

/// Local calendar day keys (`yyyy-MM-dd`), shared by the insights and the telemetry queue.
public enum DayKey {
    public static func string(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Start of the local day for a key; nil if malformed.
    public static func date(_ key: String, calendar: Calendar) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}

/// Everything the Insights tab shows, derived from the stored days. Pure: tests feed it days and a date.
public struct InsightsSummary: Sendable, Equatable {
    /// Typing speed the "time saved" estimate assumes (an average typist).
    public static let typingWordsPerMinute: Double = 40
    /// A typical manuscript page.
    public static let wordsPerPage = 250
    /// Weeks shown in the activity grid.
    public static let heatmapWeeks = 20
    /// Below this much recorded speech the speaking speed is not meaningful yet.
    public static let minimumSecondsForSpeed: Double = 20

    public struct Cell: Sendable, Equatable, Identifiable {
        public var id: String { date }
        public var date: String
        public var words: Int
        public var dictations: Int
        /// 0 = nothing, 1…4 = quartiles of the busiest day in the grid.
        public var level: Int
        /// Days after today (the rest of the current week): drawn empty.
        public var isFuture: Bool
    }

    public var totalWords = 0
    public var totalDictations = 0
    public var totalSpeechSeconds: Double = 0
    public var todayDictations = 0
    public var hold = 0
    public var handsFree = 0
    public var russian = 0
    public var english = 0
    public var mixed = 0
    /// Dictations per language bucket (see `InsightsDay.languages`), old days' counters folded in.
    public var languages: [String: Int] = [:]
    public var hours: [Int] = Array(repeating: 0, count: InsightsDay.hoursPerDay)
    public var currentStreak = 0
    public var longestStreak = 0
    /// Columns are weeks (oldest first), each with 7 days starting on `calendar.firstWeekday`.
    public var weeks: [[Cell]] = []

    public var isEmpty: Bool { totalDictations == 0 }

    /// Words per minute of recorded speech; nil until there is enough speech to say.
    public var wordsPerMinute: Int? {
        guard totalSpeechSeconds >= Self.minimumSecondsForSpeed, totalWords > 0 else { return nil }
        return Int((Double(totalWords) / (totalSpeechSeconds / 60)).rounded())
    }

    /// Typing the same words at `typingWordsPerMinute`, minus the time spent dictating. Estimate.
    public var timeSavedSeconds: Double {
        max(0, Double(totalWords) / Self.typingWordsPerMinute * 60 - totalSpeechSeconds)
    }

    /// How many times faster than typing (nil while the speed is unknown).
    public var speedupOverTyping: Double? {
        wordsPerMinute.map { Double($0) / Self.typingWordsPerMinute }
    }

    public var pages: Double { Double(totalWords) / Double(Self.wordsPerPage) }

    public init() {}

    public init(days: [InsightsDay], now: Date = Date(), calendar: Calendar = .current) {
        let today = DayKey.string(now, calendar: calendar)
        var byDate: [String: InsightsDay] = [:]
        for day in days { byDate[day.date] = day }

        for day in days {
            totalWords += day.words
            totalDictations += day.dictations
            totalSpeechSeconds += day.speechSeconds
            hold += day.hold
            handsFree += day.handsFree
            russian += day.russian
            english += day.english
            mixed += day.mixed
            for (code, count) in day.languages { languages[code, default: 0] += count }
            if day.russian > 0 { languages["ru", default: 0] += day.russian }
            if day.english > 0 { languages["en", default: 0] += day.english }
            if day.mixed > 0 { languages["mixed", default: 0] += day.mixed }
            for (hour, count) in day.hours.enumerated() where hour < hours.count { hours[hour] += count }
        }
        todayDictations = byDate[today]?.dictations ?? 0

        // Streaks: consecutive local days with at least one dictation.
        let active = Set(days.filter { $0.dictations > 0 }.map(\.date))
        let todayStart = calendar.startOfDay(for: now)
        func key(_ offset: Int) -> String {
            DayKey.string(calendar.date(byAdding: .day, value: offset, to: todayStart) ?? todayStart, calendar: calendar)
        }
        // Today without a dictation yet doesn't break the streak — it isn't over.
        var offset = active.contains(today) ? 0 : -1
        while active.contains(key(offset)) {
            currentStreak += 1
            offset -= 1
        }
        let sortedDates = active.compactMap { DayKey.date($0, calendar: calendar) }.sorted()
        var run = 0
        var previous: Date?
        for date in sortedDates {
            if let previous, calendar.dateComponents([.day], from: previous, to: date).day == 1 {
                run += 1
            } else {
                run = 1
            }
            longestStreak = max(longestStreak, run)
            previous = date
        }

        // Activity grid: `heatmapWeeks` columns ending with the current week.
        let weekday = calendar.component(.weekday, from: todayStart)
        let daysIntoWeek = (weekday - calendar.firstWeekday + 7) % 7
        guard let thisWeekStart = calendar.date(byAdding: .day, value: -daysIntoWeek, to: todayStart),
              let gridStart = calendar.date(byAdding: .weekOfYear, value: -(Self.heatmapWeeks - 1), to: thisWeekStart)
        else { return }
        var cells: [Cell] = []
        for index in 0..<(Self.heatmapWeeks * 7) {
            guard let date = calendar.date(byAdding: .day, value: index, to: gridStart) else { continue }
            let k = DayKey.string(date, calendar: calendar)
            let day = byDate[k]
            cells.append(Cell(date: k, words: day?.words ?? 0, dictations: day?.dictations ?? 0,
                              level: 0, isFuture: date > todayStart))
        }
        let busiest = cells.map(\.words).max() ?? 0
        for i in cells.indices {
            cells[i].level = Self.level(words: cells[i].words, dictations: cells[i].dictations, busiest: busiest)
        }
        weeks = stride(from: 0, to: cells.count, by: 7).map { Array(cells[$0..<min($0 + 7, cells.count)]) }
    }

    /// 0 for an empty day; otherwise 1…4 by share of the busiest day (any dictation shows at least 1).
    static func level(words: Int, dictations: Int, busiest: Int) -> Int {
        guard dictations > 0 || words > 0 else { return 0 }
        guard busiest > 0 else { return 1 }
        let share = Double(words) / Double(busiest)
        return min(4, max(1, Int((share * 4).rounded(.up))))
    }
}
