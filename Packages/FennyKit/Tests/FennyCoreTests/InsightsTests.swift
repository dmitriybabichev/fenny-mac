import Foundation
import Testing
@testable import FennyCore

private func utcCalendar(firstWeekday: Int = 2) -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    c.firstWeekday = firstWeekday
    return c
}

private func date(_ s: String, hour: Int = 12) -> Date {
    let cal = utcCalendar()
    let d = DayKey.date(s, calendar: cal)!
    return cal.date(byAdding: .hour, value: hour, to: d)!
}

private func day(_ key: String, dictations: Int = 1, words: Int = 10, seconds: Double = 5) -> InsightsDay {
    var d = InsightsDay(date: key)
    d.dictations = dictations
    d.words = words
    d.speechSeconds = seconds
    return d
}

@Suite struct InsightsLanguageTests {
    @Test func classifiesByScript() {
        #expect(InsightsLanguage.classify(text: "Привет, мир.", detectedLanguage: "ru") == .russian)
        #expect(InsightsLanguage.classify(text: "Hello world.", detectedLanguage: "en") == .english)
        #expect(InsightsLanguage.classify(text: "Сделай рефакторинг useEffect.", detectedLanguage: "ru") == .mixed)
        #expect(InsightsLanguage.classify(text: "42", detectedLanguage: "en") == .english)
        #expect(InsightsLanguage.classify(text: "42", detectedLanguage: nil) == .russian)
        // Per-language buckets (multi-language dictation).
        #expect(InsightsLanguage.code(text: "Hola, ¿qué tal?", detectedLanguage: "es") == "es")
        #expect(InsightsLanguage.code(text: "Guten Morgen.", detectedLanguage: "de") == "de")
        #expect(InsightsLanguage.code(text: "Konnichiwa.", detectedLanguage: "ja") == "other")
        #expect(InsightsLanguage.code(text: "Сделай рефакторинг useEffect.", detectedLanguage: "ru") == "mixed")
        #expect(InsightsLanguage.code(text: "Привет.", detectedLanguage: nil) == "ru")
        #expect(InsightsLanguage.code(text: "Hello.", detectedLanguage: nil) == "en")
    }
}

@Suite struct InsightsSummaryTests {
    @Test func emptyIsEmpty() {
        let s = InsightsSummary(days: [], now: date("2026-11-08"), calendar: utcCalendar())
        #expect(s.isEmpty)
        #expect(s.wordsPerMinute == nil)
        #expect(s.timeSavedSeconds == 0)
        #expect(s.currentStreak == 0)
        #expect(s.longestStreak == 0)
        #expect(s.weeks.count == InsightsSummary.heatmapWeeks)
        #expect(s.weeks.allSatisfy { $0.count == 7 })
    }

    @Test func totalsSpeedAndTimeSaved() {
        // 300 words in 120 s of speech → 150 wpm; typing them at 40 wpm = 450 s; saved 330 s.
        let s = InsightsSummary(days: [day("2026-11-07", dictations: 3, words: 200, seconds: 80),
                                       day("2026-11-08", dictations: 2, words: 100, seconds: 40)],
                                now: date("2026-11-08"), calendar: utcCalendar())
        #expect(s.totalWords == 300)
        #expect(s.totalDictations == 5)
        #expect(s.todayDictations == 2)
        #expect(s.wordsPerMinute == 150)
        #expect(s.timeSavedSeconds == 330)
        #expect(s.pages == 1.2)
    }

    @Test func speedNeedsEnoughSpeech() {
        let s = InsightsSummary(days: [day("2026-11-08", words: 10, seconds: 5)], now: date("2026-11-08"), calendar: utcCalendar())
        #expect(s.wordsPerMinute == nil)
    }

    @Test func streaks() {
        let days = ["2026-10-01", "2026-10-02", "2026-10-03", "2026-10-04", // 4 in a row
                    "2026-11-06", "2026-11-07"].map { day($0) }
        // Today (8th) has nothing yet: the streak of 6–7 still counts.
        let s = InsightsSummary(days: days, now: date("2026-11-08"), calendar: utcCalendar())
        #expect(s.currentStreak == 2)
        #expect(s.longestStreak == 4)
        // A day without dictation breaks it.
        let later = InsightsSummary(days: days, now: date("2026-11-09"), calendar: utcCalendar())
        #expect(later.currentStreak == 0)
        let withToday = InsightsSummary(days: days + [day("2026-11-08")], now: date("2026-11-08"), calendar: utcCalendar())
        #expect(withToday.currentStreak == 3)
        // Days with zero dictations don't count.
        let zero = InsightsSummary(days: [day("2026-11-08", dictations: 0, words: 0)], now: date("2026-11-08"), calendar: utcCalendar())
        #expect(zero.currentStreak == 0)
    }

    @Test func heatmapEndsWithCurrentWeekAndScalesLevels() {
        // 2026-11-08 is a Sunday; weeks start on Monday → today is the last cell of the last column.
        let s = InsightsSummary(days: [day("2026-11-08", words: 100), day("2026-11-02", words: 20),
                                       day("2026-11-03", words: 0, seconds: 0)],
                                now: date("2026-11-08"), calendar: utcCalendar(firstWeekday: 2))
        let last = s.weeks.last!
        #expect(last.first?.date == "2026-11-02")
        #expect(last.last?.date == "2026-11-08")
        #expect(last.last?.level == 4)
        #expect(last.first?.level == 1)
        #expect(last[1].level == 1) // a dictation with no words still shows
        #expect(last[2].level == 0)
        #expect(!last.contains { $0.isFuture })
        #expect(s.weeks.first?.first?.date == "2026-06-22")

        // Sunday-first calendar: today opens a new column, the rest of it is in the future.
        let sundayFirst = InsightsSummary(days: [], now: date("2026-11-08"), calendar: utcCalendar(firstWeekday: 1))
        #expect(sundayFirst.weeks.last?.first?.date == "2026-11-08")
        #expect(sundayFirst.weeks.last?.dropFirst().allSatisfy(\.isFuture) == true)
    }

    @Test func levels() {
        #expect(InsightsSummary.level(words: 0, dictations: 0, busiest: 100) == 0)
        #expect(InsightsSummary.level(words: 1, dictations: 1, busiest: 100) == 1)
        #expect(InsightsSummary.level(words: 26, dictations: 1, busiest: 100) == 2)
        #expect(InsightsSummary.level(words: 75, dictations: 1, busiest: 100) == 3)
        #expect(InsightsSummary.level(words: 100, dictations: 1, busiest: 100) == 4)
    }

    @Test func oldFilesDecodeWithMissingFields() throws {
        let json = #"[{"date":"2026-11-01","words":5,"hours":[1,2]}]"#
        let days = try JSONDecoder().decode([InsightsDay].self, from: Data(json.utf8))
        #expect(days.first?.words == 5)
        #expect(days.first?.dictations == 0)
        #expect(days.first?.hours.count == 24)
        #expect(days.first?.hours.prefix(2) == [1, 2])
    }
}

@MainActor
@Suite struct InsightsStoreTests {
    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "insights-\(UUID().uuidString)")
    }

    @Test func recordsAggregatesOnlyAndPersists() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = InsightsStore(directory: dir, calendar: utcCalendar())
        store.recordDictation(text: "Сделай рефакторинг useEffect в компоненте Sidebar.", detectedLanguage: "ru",
                              speechSeconds: 4.5, handsFree: false, now: date("2026-11-08", hour: 9))
        store.recordDictation(text: "Hello there.", detectedLanguage: "en",
                              speechSeconds: 1.5, handsFree: true, now: date("2026-11-08", hour: 21))
        store.recordDictation(text: "Привет.", detectedLanguage: "ru",
                              speechSeconds: 1, handsFree: false, now: date("2026-11-09", hour: 9))

        let reopened = InsightsStore(directory: dir, calendar: utcCalendar())
        #expect(reopened.days.count == 2)
        let first = try #require(reopened.days.first)
        #expect(first.date == "2026-11-08")
        #expect(first.dictations == 2)
        #expect(first.words == 8)
        #expect(first.speechSeconds == 6)
        #expect(first.hold == 1)
        #expect(first.handsFree == 1)
        #expect(first.languages == ["mixed": 1, "en": 1])
        #expect(first.hours[9] == 1)
        #expect(first.hours[21] == 1)
        #expect(reopened.days.last?.languages == ["ru": 1])

        // Never the text itself.
        let raw = try String(contentsOf: store.fileURL, encoding: .utf8)
        #expect(!raw.contains("useEffect"))
        #expect(!raw.contains("Hello"))
        let attributes = try FileManager.default.attributesOfItem(atPath: store.fileURL.path)
        #expect((attributes[.posixPermissions] as? Int) == 0o600)
    }

    @Test func resetDeletesEverything() {
        let dir = tempDir()
        let store = InsightsStore(directory: dir, calendar: utcCalendar())
        store.recordDictation(text: "Привет.", detectedLanguage: "ru", speechSeconds: 1, handsFree: false,
                              now: date("2026-11-08"))
        store.reset()
        #expect(store.days.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: dir.path))
        #expect(InsightsStore(directory: dir, calendar: utcCalendar()).days.isEmpty)
    }
}
