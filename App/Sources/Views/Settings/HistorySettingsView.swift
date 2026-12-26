import SwiftUI
import FennyCore

struct HistorySettingsView: View {
    @Bindable var model: AppViewModel
    @State private var query = ""
    @State private var confirmClear = false
    /// Rows shown before «Показать ещё»: the settings ScrollView lays out every row up front, so a
    /// long history made the tab switch noticeably slow.
    @State private var visibleCount = 40
    private static let pageSize = 40
    @Environment(\.snapshotMode) private var snapshotMode

    private var filtered: [HistoryRow] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return model.history }
        return model.history.filter { $0.text.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            PageHeader(
                title: String(localized: "История"),
                subtitle: String(localized: "Последние диктовки. Хранятся только на этом Mac.")
            )

            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Хранить историю")
                        .font(.fennyBody)
                        .foregroundStyle(Color.fennyText)
                    Text(retentionDetail)
                        .font(.fennyCaption)
                        .foregroundStyle(Color.fennyTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                SegmentedPicker(
                    selection: $model.settings.historyRetention,
                    items: HistoryRetention.allCases.map { ($0, $0.title) }
                )
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fennyCard()

            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    FennyIcon(.search, size: 14)
                        .foregroundStyle(Color.fennyTextTertiary)
                    if snapshotMode {
                        Text("Поиск по тексту")
                            .font(.fennyBody)
                            .foregroundStyle(Color.fennyTextTertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        TextField("Поиск по тексту", text: $query)
                            .onChange(of: query) { visibleCount = Self.pageSize }
                            .textFieldStyle(.plain)
                            .font(.fennyBody)
                            .foregroundStyle(Color.fennyText)
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: Theme.radiusSmall + 1, style: .continuous)
                        .fill(Color.fennySurface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.radiusSmall + 1, style: .continuous)
                        .strokeBorder(Color.fennySeparator, lineWidth: 1)
                )
                Spacer()
                Button("Очистить историю…") { confirmClear = true }
                    .buttonStyle(SoftButtonStyle(compact: true, tint: .fennyDanger))
                    .disabled(model.history.isEmpty)
                    .opacity(model.history.isEmpty ? 0.5 : 1)
            }

            if filtered.isEmpty {
                emptyState.fennyCard(padding: 28)
            } else {
                let rows = filtered
                let shown = rows.prefix(visibleCount)
                LazyVStack(spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, row in
                        if index > 0 { RowDivider() }
                        HistoryRowView(row: row) {
                            model.copyHistoryItem(row)
                        } onDelete: {
                            withAnimation(Theme.quickSpring) { model.deleteHistoryItem(id: row.id) }
                        }
                    }
                }
                .fennyCard()
                if rows.count > shown.count {
                    Button(String(localized: "Показать ещё")) { visibleCount += Self.pageSize }
                        .buttonStyle(SoftButtonStyle(compact: true))
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .confirmationDialog("Очистить всю историю?", isPresented: $confirmClear) {
            Button("Очистить", role: .destructive) {
                withAnimation(Theme.quickSpring) { model.clearHistory() }
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Удалятся все \(model.history.count) записей. Это нельзя отменить.")
        }
    }

    private var retentionDetail: String {
        model.settings.historyEnabled
            ? String(localized: "Записи старше этого срока удаляются сами.")
            : String(localized: "Текст не сохраняется после вставки. Уже сохранённая история удалена.")
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            FennyIcon(query.isEmpty ? .history : .search, size: 32)
                .foregroundStyle(Color.fennyTextTertiary)
            Text(!query.isEmpty ? String(localized: "Ничего не найдено")
                 : model.settings.historyEnabled ? String(localized: "История пуста") : String(localized: "История не сохраняется"))
                .font(.fennyBodyMedium)
                .foregroundStyle(Color.fennyTextSecondary)
            if query.isEmpty, model.settings.historyEnabled {
                Text("\(model.hotkeyHint) — диктовка появится здесь.")
                    .font(.fennyCaption)
                    .foregroundStyle(Color.fennyTextTertiary)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

private struct HistoryRowView: View {
    var row: HistoryRow
    var onCopy: () -> Void
    var onDelete: () -> Void
    @State private var hovering = false
    @State private var copied = false

    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.locale = .interface
        f.unitsStyle = .short
        return f
    }()

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text(row.text)
                    .font(.fennyBody)
                    .foregroundStyle(Color.fennyText)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Text(Self.relative.localizedString(for: min(row.date, .now), relativeTo: .now))
                    if let app = row.appName {
                        Text("·")
                        Text(app)
                    }
                    Text("·")
                    Text("\(Int(row.duration.rounded())) с")
                }
                .font(.fennyCaption)
                .foregroundStyle(Color.fennyTextTertiary)
            }
            Spacer(minLength: 8)
            HStack(spacing: 2) {
                Button {
                    onCopy()
                    withAnimation(Theme.quickSpring) { copied = true }
                    Task {
                        try? await Task.sleep(for: .seconds(1.2))
                        withAnimation { copied = false }
                    }
                } label: {
                    FennyIcon(copied ? .check : .copy, size: 15)
                        .foregroundStyle(copied ? Color.fennyText : Color.fennyTextSecondary)
                }
                .buttonStyle(IconButtonStyle())
                .help("Копировать")
                .accessibilityLabel(Text("Копировать"))
                Button(action: onDelete) { FennyIcon(.trash, size: 15) }
                    .buttonStyle(IconButtonStyle())
                    .help("Удалить запись")
                    .accessibilityLabel(Text("Удалить запись"))
            }
            .opacity(hovering || copied ? 1 : 0.35)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}
