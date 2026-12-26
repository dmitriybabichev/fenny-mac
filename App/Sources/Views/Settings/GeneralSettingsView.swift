import SwiftUI
import FennyCore
import FennySystem

struct GeneralSettingsView: View {
    @Bindable var model: AppViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            PageHeader(title: String(localized: "Основное"), subtitle: String(localized: "Как вызывать диктовку и как Fenny себя ведёт."))

            VStack(alignment: .leading, spacing: 10) {
                SectionLabel(title: String(localized: "Клавиша диктовки"))
                VStack(spacing: 0) {
                    SettingRow(title: String(localized: "Клавиша"), subtitle: model.settings.hotkeyHint) {
                        SegmentedPicker(
                            selection: $model.settings.hotkey,
                            items: HotkeyChoice.allCases.map { ($0, $0.title) }
                        )
                    }
                    if model.hotkeyActive {
                        RowDivider()
                        HotkeyKeyCheckRow(model: model)
                    }
                    RowDivider()
                    SettingRow(title: String(localized: "Режим"), subtitle: model.settings.mode.detail) {
                        SegmentedPicker(
                            selection: $model.settings.mode,
                            items: ActivationMode.allCases.map { ($0, $0.title) }
                        )
                    }
                    RowDivider()
                    SettingRow(
                        title: String(localized: "Вставить последнюю диктовку"),
                        subtitle: String(localized: "Если текст попал не туда или запись отменена по ошибке (Esc). Ещё есть в меню Fenny.")
                    ) {
                        HStack(spacing: 10) {
                            ShortcutBadge(text: GlobalShortcut.Combination.controlOptionV.display)
                                .opacity(model.settings.pasteLastShortcutEnabled ? 1 : 0.45)
                            Toggle("", isOn: $model.settings.pasteLastShortcutEnabled)
                                .toggleStyle(FennyToggleStyle())
                                .labelsHidden()
                        }
                    }
                    if model.fnKeyNeedsFreeing {
                        RowDivider()
                        fnNote
                    }
                    if model.hotkeyNeedsRestart {
                        RowDivider()
                        RestartHint(model: model)
                    }
                }
                .fennyCard()
            }

            VStack(alignment: .leading, spacing: 10) {
                SectionLabel(title: String(localized: "Запись"))
                VStack(spacing: 0) {
                    SettingRow(title: String(localized: "Микрофон"), subtitle: microphoneNote) {
                        FennyDropdown(selection: $model.settings.microphone, items: microphoneItems)
                    }
                }
                .fennyCard()
            }

            PermissionsSection(model: model)

            VStack(alignment: .leading, spacing: 10) {
                SectionLabel(title: String(localized: "Язык"))
                VStack(spacing: 0) {
                    SettingRow(
                        title: String(localized: "Языки речи"),
                        subtitle: String(localized: "Fenny сам определяет, на каком из выбранных языков вы говорите.")
                    ) {
                        FennyMultiDropdown(
                            selection: $model.settings.languages,
                            items: DictationLanguage.supported.map { ($0, $0.title) }
                        )
                    }
                    RowDivider()
                    SettingRow(
                        title: String(localized: "Язык интерфейса"),
                        subtitle: String(localized: "Как в системе — язык macOS.")
                    ) {
                        FennyDropdown(
                            selection: Binding(
                                get: { model.interfaceLanguage },
                                set: { model.setInterfaceLanguage($0) }
                            ),
                            items: InterfaceLanguage.allCases.map { ($0, $0.title) }
                        )
                    }
                    if model.interfaceLanguageNeedsRestart {
                        RowDivider()
                        RestartHint(
                            model: model,
                            message: "Язык интерфейса сменится после перезапуска Fenny.",
                            buttonTitle: "Перезапустить сейчас"
                        )
                    }
                }
                .fennyCard()
            }

            VStack(alignment: .leading, spacing: 10) {
                SectionLabel(title: String(localized: "Оформление"))
                VStack(spacing: 0) {
                    SettingRow(
                        title: String(localized: "Тема"),
                        subtitle: String(localized: "Системная — как в macOS. Индикатор записи всегда тёмный.")
                    ) {
                        SegmentedPicker(
                            selection: $model.settings.theme,
                            items: AppTheme.allCases.map { ($0, $0.title) }
                        )
                    }
                }
                .fennyCard()
            }

            VStack(alignment: .leading, spacing: 10) {
                SectionLabel(title: String(localized: "Поведение"))
                VStack(spacing: 0) {
                    toggleRow(String(localized: "Приводить текст в порядок"),
                              String(localized: "Убирает «эээ», повторы и оговорки, расставляет заглавные и точку. Мгновенно, локально."),
                              $model.settings.cleanupEnabled)
                    RowDivider()
                    toggleRow(String(localized: "Восстанавливать буфер обмена"),
                              String(localized: "После вставки в буфер возвращается то, что там было."),
                              $model.settings.restoreClipboard)
                    RowDivider()
                    toggleRow(String(localized: "Звуки"), String(localized: "Тихие щелчки в начале и в конце записи."), $model.settings.soundsEnabled)
                    RowDivider()
                    toggleRow(String(localized: "Запускать при входе в систему"), nil, $model.settings.launchAtLogin)
                }
                .fennyCard()
            }
        }
    }

    /// The Mac's microphone, the system input, then what is connected right now. A picked device that gets
    /// disconnected is shown by name for the few seconds until the setting returns to the Mac's microphone.
    private var microphoneItems: [(MicrophoneSetting, String)] {
        var items: [(MicrophoneSetting, String)] = [
            (.mac, String(localized: "Микрофон Mac")),
            (.system, String(localized: "Как в системе")),
        ]
        items += model.microphones.map { (.device(uid: $0.uid, name: $0.name), $0.name) }
        if case .device(let uid, let name) = model.settings.microphone, !model.microphones.contains(where: { $0.uid == uid }) {
            items.append((model.settings.microphone, name))
        }
        return items
    }

    private var microphoneNote: String {
        switch model.settings.microphone {
        case .mac:
            String(localized: "Fenny слушает микрофон Mac, даже когда подключены наушники.")
        case .system:
            String(localized: "Тот, что выбран в macOS. Микрофон Bluetooth-наушников включается с задержкой и портит звук в них.")
        case .device:
            String(localized: "Пока это устройство подключено. Микрофон Bluetooth-наушников включается с задержкой и портит звук в них.")
        }
    }

    private func toggleRow(_ title: String, _ subtitle: String?, _ binding: Binding<Bool>) -> some View {
        SettingRow(title: title, subtitle: subtitle) {
            Toggle("", isOn: binding)
                .toggleStyle(FennyToggleStyle())
                .labelsHidden()
        }
    }

    private var fnNote: some View {
        HStack(alignment: .top, spacing: 12) {
            FennyIcon(.globe, size: 15)
                .foregroundStyle(Color.fennyTextSecondary)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 6) {
                // macOS' own wording (System Settings › Keyboard), so it can be matched on screen.
                Text("fn сейчас занята macOS. Чтобы она запускала диктовку: Системные настройки › Клавиатура › «Нажатие клавиши \(FennyIcon.inline(.globe))» → «действие не требуется». Или выберите другую клавишу выше.")
                    .font(.fennyCaption)
                    .foregroundStyle(Color.fennyTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Открыть настройки клавиатуры") { model.openKeyboardSettings() }
                    .buttonStyle(SoftButtonStyle(compact: true))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.fennySurfaceSecondary.opacity(0.6))
    }
}

/// The macOS permissions Fenny asks for, with their live status (refreshed every 1.5 s by the backend), so they can be
/// checked and granted again at any time — e.g. after macOS reset them or the user turned one off.
struct PermissionsSection: View {
    var model: AppViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(title: String(localized: "Разрешения"))
            VStack(spacing: 0) {
                ForEach(Array(PermissionKind.userFacing.enumerated()), id: \.element) { index, kind in
                    if index > 0 { RowDivider() }
                    row(kind)
                }
            }
            .fennyCard()
        }
        .onAppear { model.refreshPermissions() }
    }

    private func row(_ kind: PermissionKind) -> some View {
        let granted = model.permissions[kind] == .granted
        return HStack(alignment: .center, spacing: 12) {
            IconTile(icon: kind.icon, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.title)
                    .font(.fennyBody)
                    .foregroundStyle(Color.fennyText)
                Text(kind.detail)
                    .font(.fennyCaption)
                    .foregroundStyle(Color.fennyTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            if granted {
                Badge(text: String(localized: "Разрешено"), tint: .fennySuccess)
                Button(String(localized: "Открыть")) { model.openPermissionSettings(kind) }
                    .buttonStyle(SoftButtonStyle(compact: true))
                    .help(String(localized: "Открыть этот раздел Системных настроек"))
            } else {
                Badge(text: String(localized: "Не выдано"), tint: .fennyDanger)
                Button(String(localized: "Разрешить")) {
                    // Registers Fenny in the list (or shows the microphone prompt), then opens the pane.
                    model.requestPermission(kind)
                    if kind != .microphone || model.permissions[kind] == .denied {
                        model.openPermissionSettings(kind)
                    }
                }
                .buttonStyle(SoftButtonStyle(compact: true))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }
}

/// Shown only when macOS has granted Input Monitoring but still refuses the keyboard tap for this
/// running process — the one case where a restart is genuinely required.
struct RestartHint: View {
    var model: AppViewModel
    var message: LocalizedStringKey = "Разрешение выдано, но macOS применит «Мониторинг ввода» только после перезапуска. Перезапустите Fenny — и клавиша диктовки заработает."
    var buttonTitle: LocalizedStringKey = "Перезапустить Fenny"

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            FennyIcon(.refresh, size: 15)
                .foregroundStyle(Color.fennyTextSecondary)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 6) {
                Text(message)
                    .font(.fennyCaption)
                    .foregroundStyle(Color.fennyTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(buttonTitle) { model.relaunch() }
                    .buttonStyle(SoftButtonStyle(compact: true))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.fennySurfaceSecondary.opacity(0.6))
    }
}

/// A key combination shown as a small key-cap-like label ("⌃⌥V").
struct ShortcutBadge: View {
    var text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .medium, design: .rounded))
            .kerning(1)
            .foregroundStyle(Color.fennyTextSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.fennySurfaceSecondary)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.fennySeparator, lineWidth: 1)
            )
    }
}

/// Live check under the key picker: does macOS see the chosen key, does it reach Fenny, does Fenny take
/// it as a press. Lets the user (and support) tell in a few seconds why the key does nothing. Polled
/// about 8 times a second only while shown; a result stays a moment after the key is released.
struct HotkeyKeyCheckRow: View {
    var model: AppViewModel
    @State private var check: HotkeyKeyCheck = .notPressed
    @State private var keepUntil = Date.distantPast

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
            Text(check.text)
                .font(.fennyCaption)
                .foregroundStyle(Color.fennyTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .task {
            while !Task.isCancelled {
                update(model.hotkeyKeyCheck?() ?? .notPressed)
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
    }

    private var dotColor: Color {
        if check.isGood { return .fennySuccess }
        if check.isProblem { return .fennyDanger }
        return Color.fennyTextSecondary.opacity(0.5)
    }

    private func update(_ new: HotkeyKeyCheck) {
        let now = Date()
        if new == .notPressed, check != .notPressed, now < keepUntil { return }
        if new != .notPressed { keepUntil = now.addingTimeInterval(1.5) }
        if new != check { check = new }
    }
}
