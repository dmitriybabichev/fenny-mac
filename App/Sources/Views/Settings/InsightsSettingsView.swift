import SwiftUI
import FennyCore

/// Settings › «Статистика»: the user's own numbers — speaking speed, words, time saved, an activity
/// grid with streaks, and how they dictate. Everything comes from local per-day counters
/// (`InsightsService`); nothing here is ever sent.
struct InsightsSettingsView: View {
    var model: AppViewModel
    private var service = InsightsService.shared
    @State private var confirmReset = false

    init(model: AppViewModel) {
        self.model = model
    }

    var body: some View {
        let summary = service.summary()
        VStack(alignment: .leading, spacing: 28) {
            PageHeader(
                title: String(localized: "Статистика"),
                subtitle: String(localized: "Сколько вы надиктовали и как быстро говорите. Считается только на этом Mac.")
            )

            if summary.isEmpty {
                emptyState.fennyCard(padding: 28)
            } else {
                StatTiles(summary: summary)

                VStack(alignment: .leading, spacing: 10) {
                    SectionLabel(title: String(localized: "Активность"),
                                 detail: String(localized: "Последние \(InsightsSummary.heatmapWeeks) недель, по словам в день"))
                    ActivityCard(summary: summary)
                }

                VStack(alignment: .leading, spacing: 10) {
                    SectionLabel(title: String(localized: "Как вы диктуете"))
                    BreakdownCard(summary: summary)
                }
            }

            privacyFooter(isEmpty: summary.isEmpty)
        }
        .confirmationDialog(String(localized: "Сбросить статистику?"), isPresented: $confirmReset) {
            Button(String(localized: "Сбросить"), role: .destructive) {
                withAnimation(Theme.quickSpring) { model.resetInsights() }
            }
            Button(String(localized: "Отмена"), role: .cancel) {}
        } message: {
            Text("Счётчики слов, времени и дней начнутся с нуля. История и словарь не изменятся.")
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            FennyIcon(.chart, size: 32)
                .foregroundStyle(Color.fennyTextTertiary)
            Text("Пока нет статистики")
                .font(.fennyBodyMedium)
                .foregroundStyle(Color.fennyTextSecondary)
            Text("\(model.hotkeyHint) — здесь появятся скорость речи, слова и дни подряд.")
                .font(.fennyCaption)
                .foregroundStyle(Color.fennyTextTertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }

    private func privacyFooter(isEmpty: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            FennyIcon(.lock, size: 16)
                .foregroundStyle(Color.fennyTextSecondary)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text("Только на этом Mac")
                    .font(.fennyBodyMedium)
                    .foregroundStyle(Color.fennyText)
                Text("Fenny хранит по дням только числа: слова, секунды, количество диктовок. Без текста и названий приложений. Эти цифры никуда не отправляются.")
                    .font(.fennyCaption)
                    .foregroundStyle(Color.fennyTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button(String(localized: "Сбросить статистику…")) { confirmReset = true }
                .buttonStyle(SoftButtonStyle(compact: true, tint: .fennyDanger))
                .disabled(isEmpty)
                .opacity(isEmpty ? 0.5 : 1)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fennyCard()
    }
}

// MARK: - Formatting

private enum InsightsFormat {
    static func number(_ value: Int) -> String {
        value.formatted(.number.locale(.interface))
    }

    static func decimal(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1)).locale(.interface))
    }

    static func percent(_ part: Int, of total: Int) -> String {
        guard total > 0 else { return "0%" }
        return (Double(part) / Double(total)).formatted(.percent.precision(.fractionLength(0)).locale(.interface))
    }

    static func duration(_ seconds: Double) -> String {
        guard seconds >= 60 else { return String(localized: "< 1 мин") }
        let formatter = DateComponentsFormatter()
        var calendar = Calendar.current
        calendar.locale = .interface
        formatter.calendar = calendar
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = seconds >= 86_400 ? [.day, .hour] : [.hour, .minute]
        formatter.maximumUnitCount = 2
        return formatter.string(from: seconds) ?? ""
    }

    /// "8 нояб." / "Nov 8"
    static func day(_ key: String) -> String {
        guard let date = DayKey.date(key, calendar: .current) else { return key }
        return date.formatted(.dateTime.day().month(.abbreviated).locale(.interface))
    }
}

// MARK: - Top tiles

private struct StatTiles: View {
    var summary: InsightsSummary

    var body: some View {
        Grid(horizontalSpacing: 12, verticalSpacing: 12) {
            GridRow {
                StatTile(icon: .speed, title: String(localized: "Скорость речи"),
                         value: summary.wordsPerMinute.map(InsightsFormat.number) ?? "—",
                         unit: String(localized: "слов/мин"),
                         detail: speedDetail)
                StatTile(icon: .textLines, title: String(localized: "Надиктовано слов"),
                         value: InsightsFormat.number(summary.totalWords),
                         unit: nil,
                         detail: pagesDetail)
            }
            GridRow {
                StatTile(icon: .clock, title: String(localized: "Сэкономлено"),
                         value: InsightsFormat.duration(summary.timeSavedSeconds),
                         unit: nil,
                         detail: String(localized: "Оценка: если бы вы печатали со скоростью \(Int(InsightsSummary.typingWordsPerMinute)) слов/мин"))
                StatTile(icon: .waveform, title: String(localized: "Диктовок"),
                         value: InsightsFormat.number(summary.totalDictations),
                         unit: nil,
                         detail: String(localized: "Сегодня: \(InsightsFormat.number(summary.todayDictations))"))
            }
        }
    }

    private var speedDetail: String {
        guard let speedup = summary.speedupOverTyping else {
            return String(localized: "Появится после нескольких диктовок")
        }
        guard speedup >= 1.1 else { return String(localized: "Средняя по всем записям") }
        return String(localized: "≈ в \(InsightsFormat.decimal(speedup)) раза быстрее, чем печатать")
    }

    private var pagesDetail: String {
        let pages = Int(summary.pages.rounded())
        guard pages >= 1 else { return String(localized: "Пока меньше страницы текста") }
        return String(localized: "≈ \(pages) страниц текста")
    }
}

private struct StatTile: View {
    var icon: FennyIconName
    var title: String
    var value: String
    var unit: String?
    var detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                FennyIcon(icon, size: 14)
                    .foregroundStyle(Color.fennyText)
                Text(title)
                    .font(.fennyCaption.weight(.medium))
                    .foregroundStyle(Color.fennyTextSecondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(value)
                    .font(.system(size: 26, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color.fennyText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let unit {
                    Text(unit)
                        .font(.fennyBody)
                        .foregroundStyle(Color.fennyTextSecondary)
                        .lineLimit(1)
                }
            }
            Text(detail)
                .font(.fennyCaption)
                .foregroundStyle(Color.fennyTextTertiary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxHeight: .infinity, alignment: .top)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .fennyCard()
    }
}

// MARK: - Activity

private struct ActivityCard: View {
    var summary: InsightsSummary

    /// Preferred cell size; shrinks (down to `minCell`) so 20 weeks fit the card at any window width.
    static let cell: CGFloat = 20
    static let minCell: CGFloat = 9
    static let gap: CGFloat = 4
    @State private var gridWidth: CGFloat = 0

    /// Cell size that fits `gridWidth` (the card's inner width).
    private var cellSize: CGFloat {
        let columns = CGFloat(max(summary.weeks.count, 1))
        guard gridWidth > 0 else { return Self.cell }
        let fit = (gridWidth - Self.labelColumn - Self.gap * (columns - 1)) / columns
        return min(Self.cell, max(Self.minCell, fit.rounded(.down)))
    }
    private static let labelColumn: CGFloat = 28

    /// Week layout as the store counts it (the user's region), names in the interface language.
    private var calendar: Calendar {
        var c = Calendar.current
        let firstWeekday = c.firstWeekday
        c.locale = .interface
        c.firstWeekday = firstWeekday
        return c
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 28) {
                streak(summary.currentStreak, String(localized: "Текущая серия"))
                streak(summary.longestStreak, String(localized: "Самая длинная серия"))
                Spacer()
            }

            VStack(alignment: .leading, spacing: 6) {
                Color.clear.frame(height: 0)
                    .frame(maxWidth: .infinity)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
                monthLabels
                HStack(alignment: .top, spacing: 0) {
                    weekdayLabels
                    HStack(alignment: .top, spacing: Self.gap) {
                        ForEach(Array(summary.weeks.enumerated()), id: \.offset) { _, week in
                            VStack(spacing: Self.gap) {
                                ForEach(week) { cell in HeatCell(cell: cell, size: cellSize) }
                            }
                        }
                    }
                }
            }

            HStack(spacing: 6) {
                Spacer()
                Text("Меньше")
                ForEach(0..<5, id: \.self) { level in
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(HeatCell.color(level))
                        .frame(width: 11, height: 11)
                }
                Text("Больше")
            }
            .font(.fennyCaption)
            .foregroundStyle(Color.fennyTextTertiary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fennyCard()
    }

    private func streak(_ days: Int, _ title: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(days) дней")
                .font(.system(size: 17, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Color.fennyText)
            Text(title)
                .font(.fennyCaption)
                .foregroundStyle(Color.fennyTextSecondary)
        }
    }

    /// Short month name above the first column of each month.
    private var monthLabels: some View {
        ZStack(alignment: .topLeading) {
            Color.clear.frame(height: 14)
            ForEach(monthStarts, id: \.column) { item in
                Text(item.title)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.fennyTextTertiary)
                    .fixedSize()
                    .offset(x: Self.labelColumn + CGFloat(item.column) * (cellSize + Self.gap))
            }
        }
    }

    private var monthStarts: [(column: Int, title: String)] {
        var result: [(Int, String)] = []
        var previousMonth: Int?
        for (column, week) in summary.weeks.enumerated() {
            guard let first = week.first, let date = DayKey.date(first.date, calendar: calendar) else { continue }
            let month = calendar.component(.month, from: date)
            if month != previousMonth {
                // Skip a label squeezed into the very first column (it would collide with the next one).
                if previousMonth != nil || calendar.component(.day, from: date) <= 7 {
                    result.append((column, date.formatted(.dateTime.month(.abbreviated).locale(.interface))))
                }
                previousMonth = month
            }
        }
        return result
    }

    /// Every other weekday (rows 1, 3, 5), like GitHub: enough to orient without clutter.
    private var weekdayLabels: some View {
        let symbols = calendar.shortStandaloneWeekdaySymbols
        return VStack(alignment: .leading, spacing: Self.gap) {
            ForEach(0..<7, id: \.self) { row in
                let index = (calendar.firstWeekday - 1 + row) % 7
                Text(row % 2 == 0 ? symbols[index].capitalized : "")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.fennyTextTertiary)
                    .frame(width: Self.labelColumn, height: cellSize, alignment: .leading)
            }
        }
    }
}

private struct HeatCell: View {
    var cell: InsightsSummary.Cell
    var size: CGFloat

    static func color(_ level: Int) -> Color {
        switch level {
        case 1: .fennyHeat1
        case 2: .fennyHeat2
        case 3: .fennyHeat3
        case 4: .fennyHeat4
        default: .fennyHeat0
        }
    }

    var body: some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(cell.isFuture ? Color.clear : Self.color(cell.level))
            .frame(width: size, height: size)
            .help(cell.isFuture ? "" : tooltip)
    }

    private var tooltip: String {
        let day = InsightsFormat.day(cell.date)
        guard cell.dictations > 0 else { return String(localized: "\(day): без диктовок") }
        let words = String(localized: "\(cell.words) слов")
        let dictations = String(localized: "\(cell.dictations) диктовок")
        return String(localized: "\(day): \(words), \(dictations)")
    }
}

// MARK: - Breakdown

private struct BreakdownCard: View {
    var summary: InsightsSummary

    var body: some View {
        VStack(spacing: 0) {
            row(title: String(localized: "Режим")) {
                SplitBar(segments: [
                    .init(label: String(localized: "Удерживая клавишу"), count: summary.hold, color: .fennyChart1),
                    .init(label: String(localized: "Без рук"), count: summary.handsFree, color: .fennyChart2),
                ])
            }
            RowDivider()
            row(title: String(localized: "Язык")) {
                SplitBar(segments: languageSegments)
            }
            RowDivider()
            row(title: String(localized: "Время суток"), detail: peakHourText) {
                HourChart(hours: summary.hours)
            }
        }
        .fennyCard()
    }

    /// The most used languages by name, the rest (and unsupported ones) as one «Другие» — three chart colors.
    private var languageSegments: [SplitBar.Segment] {
        let named = summary.languages.filter { $0.key != "other" && $0.value > 0 }
            .sorted { ($0.value, $1.key) > ($1.value, $0.key) }
        let other = summary.languages["other"] ?? 0
        let colors: [Color] = [.fennyChart1, .fennyChart2, .fennyChart3]
        func name(_ code: String) -> String {
            code == "mixed" ? String(localized: "Вперемешку") : DictationLanguage(rawValue: code)?.title ?? code
        }
        let shown = named.count + (other > 0 ? 1 : 0) <= 3 ? named.count : 2
        let rest = named.dropFirst(shown).reduce(other) { $0 + $1.value }
        var segments = named.prefix(shown).enumerated().map {
            SplitBar.Segment(label: name($1.key), count: $1.value, color: colors[$0])
        }
        if rest > 0 { segments.append(.init(label: String(localized: "Другие"), count: rest, color: colors[segments.count])) }
        return segments
    }

    private func row(title: String, detail: String? = nil, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.fennyBody)
                    .foregroundStyle(Color.fennyText)
                Spacer()
                if let detail {
                    Text(detail)
                        .font(.fennyCaption)
                        .foregroundStyle(Color.fennyTextSecondary)
                }
            }
            content()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private var peakHourText: String? {
        guard let peak = summary.hours.indices.max(by: { summary.hours[$0] < summary.hours[$1] }),
              summary.hours[peak] > 0 else { return nil }
        let range = String(format: "%02d:00–%02d:00", peak, (peak + 1) % 24)
        return String(localized: "Чаще всего \(range)")
    }
}

/// One horizontal bar split into labelled shares; 2 pt gaps between segments, labels below
/// (identity never by color alone).
private struct SplitBar: View {
    struct Segment: Identifiable {
        var id: String { label }
        var label: String
        var count: Int
        var color: Color
    }

    var segments: [Segment]

    private var total: Int { segments.reduce(0) { $0 + $1.count } }

    var body: some View {
        let visible = segments.filter { $0.count > 0 }
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geo in
                let gaps = CGFloat(max(0, visible.count - 1)) * 2
                HStack(spacing: 2) {
                    ForEach(visible) { segment in
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(segment.color)
                            .frame(width: max(3, (geo.size.width - gaps) * CGFloat(segment.count) / CGFloat(max(total, 1))))
                    }
                }
            }
            .frame(height: 10)

            HStack(spacing: 16) {
                ForEach(segments) { segment in
                    HStack(spacing: 6) {
                        Circle().fill(segment.color).frame(width: 7, height: 7)
                        Text(segment.label)
                            .foregroundStyle(Color.fennyTextSecondary)
                        Text(InsightsFormat.percent(segment.count, of: total))
                            .monospacedDigit()
                            .foregroundStyle(Color.fennyText)
                    }
                    .font(.fennyCaption)
                }
                Spacer(minLength: 0)
            }
        }
    }
}

/// Dictations per hour of day, 24 thin bars on a baseline.
private struct HourChart: View {
    var hours: [Int]
    private let height: CGFloat = 44

    var body: some View {
        let peak = max(hours.max() ?? 0, 1)
        VStack(spacing: 5) {
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(Array(hours.enumerated()), id: \.offset) { hour, count in
                    UnevenRoundedRectangle(topLeadingRadius: 2.5, topTrailingRadius: 2.5, style: .continuous)
                        .fill(count > 0 ? Color.fennyChart1 : Color.fennyHeat0)
                        .frame(height: count > 0 ? max(3, height * CGFloat(count) / CGFloat(peak)) : 2)
                        .frame(maxWidth: .infinity)
                        .help(String(localized: "\(String(format: "%02d:00", hour)): \(count) диктовок"))
                }
            }
            .frame(height: height, alignment: .bottom)
            HStack(spacing: 0) {
                ForEach([0, 6, 12, 18], id: \.self) { hour in
                    Text(String(format: "%02d:00", hour))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(.system(size: 10))
            .foregroundStyle(Color.fennyTextTertiary)
        }
    }
}
