import SwiftUI

struct VocabularySettingsView: View {
    @Bindable var model: AppViewModel
    @State private var newCanonical = ""
    @State private var newSpoken = ""
    @State private var editing: VocabularyRow?
    @FocusState private var canonicalFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            PageHeader(
                title: String(localized: "Словарь"),
                subtitle: String(localized: "Термины, которые Fenny должен писать правильно: Kubernetes, useEffect, названия проектов.")
            )

            VStack(alignment: .leading, spacing: 10) {
                SectionLabel(title: String(localized: "Добавить термин"))
                addForm.fennyCard(padding: 16)
                SettingRow(
                    title: String(localized: "Запоминать исправленные слова"),
                    subtitle: String(localized: "Поправьте слово после диктовки и нажмите Enter — Fenny добавит его в словарь.")
                ) {
                    Toggle("", isOn: $model.settings.suggestCorrections)
                        .toggleStyle(FennyToggleStyle())
                        .labelsHidden()
                }
                .fennyCard()
            }

            VStack(alignment: .leading, spacing: 10) {
                SectionLabel(title: String(localized: "Термины"), detail: model.vocabulary.isEmpty ? nil : String(localized: "\(model.vocabulary.count) терминов"))
                if model.vocabulary.isEmpty {
                    emptyState.fennyCard(padding: 24)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(model.vocabulary.enumerated()), id: \.element.id) { index, row in
                            if index > 0 { RowDivider() }
                            VocabularyRowView(row: row) {
                                editing = row
                            } onDelete: {
                                withAnimation(Theme.quickSpring) { model.deleteVocabulary(id: row.id) }
                            }
                        }
                    }
                    .fennyCard()
                }
            }
        }
        .sheet(item: $editing) { row in
            VocabularyEditorSheet(row: row) { updated in
                model.updateVocabulary(updated)
            }
        }
    }

    private var addForm: some View {
        // Labels above the fields, short examples inside: a whole instruction as a placeholder got cut
        // off («Как звучит: кубернетис, ку…»).
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .bottom, spacing: 10) {
                labeled(String(localized: "Как пишется")) {
                    FennyTextField(placeholder: "Kubernetes", text: $newCanonical)
                        .focused($canonicalFocused)
                }
                .frame(width: 190)
                labeled(String(localized: "Как произносят")) {
                    FennyTextField(placeholder: String(localized: "кубернетис, кубер"), text: $newSpoken)
                        .onSubmit(add)
                }
                Button("Добавить", action: add)
                    .buttonStyle(AccentButtonStyle(compact: true))
                    .disabled(newCanonical.trimmingCharacters(in: .whitespaces).isEmpty)
                    .opacity(newCanonical.trimmingCharacters(in: .whitespaces).isEmpty ? 0.5 : 1)
            }
            Text("Произношение можно не указывать. Несколько вариантов — через запятую.")
                .font(.fennyCaption)
                .foregroundStyle(Color.fennyTextTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func labeled<Field: View>(_ title: String, @ViewBuilder field: () -> Field) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.fennyCaption)
                .foregroundStyle(Color.fennyTextSecondary)
                .lineLimit(1)
            field()
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            FennyIcon(.book, size: 32)
                .foregroundStyle(Color.fennyTextTertiary)
            Text("Словарь пуст")
                .font(.fennyBodyMedium)
                .foregroundStyle(Color.fennyTextSecondary)
            Text("Добавьте термины, которые Fenny пишет неправильно.")
                .font(.fennyCaption)
                .foregroundStyle(Color.fennyTextTertiary)
        }
        .frame(maxWidth: .infinity)
    }

    private func add() {
        let canonical = newCanonical.trimmingCharacters(in: .whitespaces)
        guard !canonical.isEmpty else { return }
        withAnimation(Theme.quickSpring) {
            model.addVocabulary(canonical: canonical, spokenForms: newSpoken.split(separator: ",").map(String.init))
        }
        newCanonical = ""
        newSpoken = ""
        canonicalFocused = true
    }
}

private struct VocabularyRowView: View {
    var row: VocabularyRow
    var onEdit: () -> Void
    var onDelete: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(row.canonical)
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.fennyText)
                Text(row.spokenForms.isEmpty ? String(localized: "Без вариантов произношения") : row.spokenForms.joined(separator: " · "))
                    .font(.fennyCaption)
                    .foregroundStyle(row.spokenForms.isEmpty ? Color.fennyTextTertiary : Color.fennyTextSecondary)
            }
            Spacer()
            HStack(spacing: 2) {
                Button(action: onEdit) { FennyIcon(.pencil, size: 15) }
                    .buttonStyle(IconButtonStyle())
                    .help("Изменить")
                    .accessibilityLabel(Text("Изменить"))
                Button(action: onDelete) { FennyIcon(.trash, size: 15) }
                    .buttonStyle(IconButtonStyle())
                    .help("Удалить")
                    .accessibilityLabel(Text("Удалить"))
            }
            .opacity(hovering ? 1 : 0.35)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2, perform: onEdit)
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// Edit sheet for one term.
struct VocabularyEditorSheet: View {
    @State var row: VocabularyRow
    var onSave: (VocabularyRow) -> Void
    @State private var spoken: String
    @Environment(\.dismiss) private var dismiss

    init(row: VocabularyRow, onSave: @escaping (VocabularyRow) -> Void) {
        _row = State(initialValue: row)
        _spoken = State(initialValue: row.spokenForms.joined(separator: ", "))
        self.onSave = onSave
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Изменить термин")
                .font(.fennyHeadline)
                .foregroundStyle(Color.fennyText)
            VStack(alignment: .leading, spacing: 6) {
                Text("Как писать").font(.fennyCaption).foregroundStyle(Color.fennyTextSecondary)
                FennyTextField(placeholder: "Kubernetes", text: $row.canonical)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Как звучит (через запятую)").font(.fennyCaption).foregroundStyle(Color.fennyTextSecondary)
                FennyTextField(placeholder: String(localized: "кубернетис, кубер"), text: $spoken)
            }
            HStack {
                Spacer()
                Button("Отмена") { dismiss() }
                    .buttonStyle(GhostButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button("Сохранить") {
                    row.spokenForms = spoken.split(separator: ",").map(String.init)
                    onSave(row)
                    dismiss()
                }
                .buttonStyle(AccentButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(row.canonical.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 400)
        .background(Color.fennyBackground)
    }
}

/// Rounded text field matching the cards.
struct FennyTextField: View {
    var placeholder: String
    @Binding var text: String
    @FocusState private var focused: Bool
    @Environment(\.snapshotMode) private var snapshotMode

    var body: some View {
        Group {
            if snapshotMode {
                // AppKit-backed TextField doesn't render in ImageRenderer.
                Text(text.isEmpty ? placeholder : text)
                    .foregroundStyle(text.isEmpty ? Color.fennyTextTertiary : Color.fennyText)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                TextField(placeholder, text: $text)
                    .textFieldStyle(.plain)
                    .foregroundStyle(Color.fennyText)
                    .focused($focused)
            }
        }
            .font(.fennyBody)
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusSmall + 1, style: .continuous)
                    .fill(Color.fennySurfaceSecondary)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusSmall + 1, style: .continuous)
                    .strokeBorder(focused ? Color.fennyText.opacity(0.6) : Color.fennyHairline, lineWidth: 1)
            )
            .animation(.easeOut(duration: 0.15), value: focused)
    }
}
