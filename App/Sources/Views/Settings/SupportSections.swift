import AppKit
import FennyCore
import SwiftUI

/// Settings › About › «Поддержка»: report a problem, mail, Telegram.
struct SupportSection: View {
    var model: AppViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(title: String(localized: "Поддержка"))
            VStack(spacing: 0) {
                SettingRow(
                    title: String(localized: "Сообщить о проблеме"),
                    subtitle: String(localized: "Соберёт диагностику: версии, состояние модели и разрешений, журнал Fenny. Вы увидите всё перед отправкой.")
                ) {
                    Button(String(localized: "Сообщить…")) { model.reportProblem(from: .settings) }
                        .buttonStyle(SoftButtonStyle(compact: true))
                }
                RowDivider()
                SettingRow(title: String(localized: "Почта"), subtitle: AppLinks.supportEmail) {
                    Button(String(localized: "Написать")) {
                        if let url = URL(string: "mailto:\(AppLinks.supportEmail)") { NSWorkspace.shared.open(url) }
                    }
                    .buttonStyle(SoftButtonStyle(compact: true))
                }
                if let telegram = AppLinks.supportTelegram {
                    RowDivider()
                    SettingRow(title: "Telegram", subtitle: AppLinks.supportTelegramHandle) {
                        Button(String(localized: "Открыть")) { NSWorkspace.shared.open(telegram) }
                            .buttonStyle(SoftButtonStyle(compact: true))
                    }
                }
            }
            .fennyCard()
        }
    }
}

/// «Помогать улучшать Fenny» with the full disclosure of what is sent.
struct UsageStatisticsCard: View {
    @Bindable var model: AppViewModel
    /// Snapshot hook: render with the details open.
    var showsDetails = false
    @State private var detailsOpen = false
    @Environment(\.snapshotMode) private var snapshotMode

    private var telemetry: TelemetryService { TelemetryService.shared }
    private var isOpen: Bool { detailsOpen || showsDetails }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingRow(
                title: String(localized: "Помогать улучшать Fenny"),
                subtitle: String(localized: "Обезличенные счётчики (сколько диктовок и ошибок, как быстро работает распознавание) и отчёты о сбоях. Без текста, звука и названий приложений.")
            ) {
                Toggle("", isOn: $model.settings.shareUsageStatistics)
                    .toggleStyle(FennyToggleStyle())
                    .labelsHidden()
            }
            RowDivider()
            Button {
                withAnimation(Theme.quickSpring) { detailsOpen.toggle() }
            } label: {
                HStack(spacing: 6) {
                    FennyIcon(.chevronRight, size: 13)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                    Text("Что именно отправляется")
                        .font(.fennyBody)
                    Spacer()
                }
                .foregroundStyle(Color.fennyTextSecondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isOpen {
                details
                    .padding(.horizontal, 16)
                    .padding(.bottom, 14)
                    .transition(.opacity)
            }
        }
        .fennyCard()
    }

    private var details: some View {
        // Reading `revision` keeps the preview current while dictations are counted.
        let _ = telemetry.revision
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                sentLine(String(localized: "Счётчики за каждый день: диктовки, слова, секунды речи, «удерживать» и «без рук», отмены"))
                sentLine(String(localized: "Ошибки — только их тип (например, «нет сети»), без текста"))
                sentLine(String(localized: "Языки речи: сколько диктовок на каждом языке"))
                sentLine(String(localized: "Скорость: медиана и 90-й процентиль задержки"))
                sentLine(String(localized: "Версия Fenny, основная версия macOS, семейство чипа (например, M2), язык интерфейса, модель"))
                sentLine(String(localized: "Отчёты о сбоях Fenny — без имени пользователя, путей и идентификаторов Mac"))
                sentLine(String(localized: "Случайный идентификатор установки — ни с чем не связан, можно сменить"))
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    FennyIcon(.lock, size: 13)
                        .foregroundStyle(Color.fennyText)
                        .frame(width: 14)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
                    Text("Никогда: звук, тексты диктовок, история, словарь, названия приложений и окон, пути к файлам.")
                        .font(.fennyCaption)
                        .foregroundStyle(Color.fennyText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Text(statusText)
                .font(.fennyCaption)
                .foregroundStyle(Color.fennyTextSecondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 6) {
                Text(telemetry.lastSentPayloadJSON == nil
                     ? String(localized: "Следующая отправка (так она выглядит сейчас)")
                     : String(localized: "Последняя отправка, как есть"))
                    .font(.fennySectionLabel)
                    .foregroundStyle(Color.fennyTextTertiary)
                json
                    .frame(height: 180)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
                            .fill(Color.fennySurfaceSecondary)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous))
            }

            HStack(spacing: 10) {
                Text("Идентификатор: \(String(telemetry.installID.prefix(8)))…")
                    .font(.fennyCaption.monospaced())
                    .foregroundStyle(Color.fennyTextSecondary)
                Spacer()
                Button(String(localized: "Сменить идентификатор")) { telemetry.regenerateInstallID() }
                    .buttonStyle(SoftButtonStyle(compact: true))
            }
        }
    }

    private var payloadText: String { telemetry.lastSentPayloadJSON ?? telemetry.nextPayloadJSON }

    @ViewBuilder
    private var json: some View {
        if snapshotMode {
            Text(String(payloadText.prefix(900)))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Color.fennyTextSecondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(10)
                .clipped()
        } else {
            ReadOnlyTextView(text: payloadText)
        }
    }

    private var statusText: String {
        if !model.settings.shareUsageStatistics {
            return String(localized: "Сейчас выключено: ничего не собирается и не отправляется.")
        }
        if let date = telemetry.lastSentAt {
            return String(localized: "Последняя отправка: \(date.formatted(date: .abbreviated, time: .shortened)). Не чаще раза в день.")
        }
        return String(localized: "Ещё ничего не отправлялось. Первая отправка — на следующий день, не чаще раза в день.")
    }

    private func sentLine(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle()
                .fill(Color.fennyTextTertiary)
                .frame(width: 4, height: 4)
                .frame(width: 14)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 3 }
            Text(text)
                .font(.fennyCaption)
                .foregroundStyle(Color.fennyTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
