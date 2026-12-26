import Foundation
import Observation
import FennyCore

/// «Статистика»: the user's own per-day dictation counters (Settings › Statistics).
///
/// Always on, local only, never sent — separate from `TelemetryService` and unaffected
/// by its toggle. Holds counts and sums per day; the text of a dictation is only looked at in
/// memory to count words and tell the script apart.
@MainActor
@Observable
final class InsightsService {
    /// Replaced by `AppContainer` (QA runs get a scratch folder).
    static var shared = InsightsService(directory: InsightsStore.defaultDirectory)

    @ObservationIgnored private let store: InsightsStore
    /// Bumped on every change so views recompute the summary.
    private(set) var revision = 0

    init(directory: URL) {
        store = InsightsStore(directory: directory)
    }

    func recordDictation(text: String, detectedLanguage: String?, speechSeconds: Double, handsFree: Bool) {
        store.recordDictation(text: text, detectedLanguage: detectedLanguage, speechSeconds: speechSeconds,
                              handsFree: handsFree)
        revision += 1
    }

    func summary(now: Date = Date()) -> InsightsSummary {
        _ = revision
        return store.summary(now: now)
    }

    func reset() {
        store.reset()
        FennyLog.shared.info("Statistics reset")
        revision += 1
    }

    /// QA / mock only: replace the stored days.
    func replaceAll(_ days: [InsightsDay]) {
        store.replaceAll(days)
        revision += 1
    }

    /// Plausible, deterministic sample data for the mock backend and snapshots: ~4 months of use
    /// with gaps, a current streak and working-hours peaks.
    static func sampleDays(now: Date = Date(), calendar: Calendar = .current) -> [InsightsDay] {
        var generator = SplitMix(seed: 7)
        var days: [InsightsDay] = []
        let today = calendar.startOfDay(for: now)
        for offset in stride(from: -125, through: 0, by: 1) {
            guard let date = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
            let weekday = calendar.component(.weekday, from: date)
            let weekend = weekday == 1 || weekday == 7
            let roll = generator.next()
            // Started using it ~4 months ago; skips some days, most weekends; the last 9 days in a row.
            let active = offset >= -8 || (weekend ? roll < 0.2 : roll < 0.78)
            guard active else { continue }
            var day = InsightsDay(date: DayKey.string(date, calendar: calendar))
            let ramp = 0.45 + 0.55 * Double(125 + offset) / 125
            day.dictations = max(1, Int((Double(4 + Int(generator.next() * 22)) * ramp).rounded()))
            day.words = day.dictations * (14 + Int(generator.next() * 20))
            day.speechSeconds = Double(day.words) / (128 + generator.next() * 30) * 60
            day.handsFree = Int(Double(day.dictations) * (0.2 + generator.next() * 0.2))
            day.hold = day.dictations - day.handsFree
            let english = Int(Double(day.dictations) * (0.55 + generator.next() * 0.15))
            let spanish = Int(Double(day.dictations) * 0.2)
            day.languages = ["en": english, "es": spanish, "de": day.dictations - english - spanish]
            let peaks = [9, 10, 10, 11, 11, 12, 14, 15, 15, 16, 16, 17, 18, 21]
            for _ in 0..<day.dictations {
                day.hours[peaks[Int(generator.next() * Double(peaks.count)) % peaks.count]] += 1
            }
            days.append(day)
        }
        return days
    }
}

/// Tiny deterministic generator for sample data.
private struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Double(z >> 11) / Double(1 << 53)
    }
}
