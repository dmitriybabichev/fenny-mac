import AppKit
import FennyCore
import SwiftUI

/// «Сообщить о проблеме»: what happened, exactly what the report contains, and how to send it.
struct ProblemReportView: View {
    static let windowSize = CGSize(width: 660, height: 720)

    @Bindable var session: ProblemReportSession
    @State private var previewTab: PreviewTab = .summary
    @Environment(\.snapshotMode) private var snapshotMode

    enum PreviewTab: Hashable { case summary, log, crashes }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PageHeader(
                title: String(localized: "Сообщить о проблеме"),
                subtitle: String(localized: "Fenny соберёт диагностику на этом Mac. Ничего не уйдёт, пока вы сами не отправите отчёт. Звук, тексты диктовок, история и словарь в отчёт не попадают.")
            )

            VStack(alignment: .leading, spacing: 10) {
                SectionLabel(title: String(localized: "Что случилось?"))
                descriptionField
            }

            VStack(alignment: .leading, spacing: 10) {
                SectionLabel(title: String(localized: "Что будет в отчёте"),
                             detail: String(localized: "Ровно этот текст и эти файлы — можно проверить перед отправкой."))
                contents
            }

            actions
        }
        .padding(.horizontal, 32)
        .padding(.top, 40)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.fennyBackground)
    }

    // MARK: Pieces

    private var descriptionField: some View {
        ZStack(alignment: .topLeading) {
            if session.userDescription.isEmpty {
                Text(placeholder)
                    .font(.fennyBody)
                    .foregroundStyle(Color.fennyTextTertiary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .allowsHitTesting(false)
            }
            if !snapshotMode {
                TextEditor(text: $session.userDescription)
                    .font(.fennyBody)
                    .foregroundStyle(Color.fennyText)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 76, maxHeight: 76, alignment: .topLeading)
        .fennyCard()
    }

    private var placeholder: String {
        switch session.origin {
        case .crash: String(localized: "Что вы делали, когда Fenny закрылся? (необязательно)")
        case .downloadError: String(localized: "Например: загрузка обрывается на 40% через Wi-Fi в офисе.")
        default: String(localized: "Например: после нажатия fn ничего не происходит в Telegram.")
        }
    }

    private var contents: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 7) {
                includedLine(.info, String(localized: "Версия Fenny и macOS, модель Mac, процессор, память"))
                includedLine(.waveform, String(localized: "Состояние модели и разрешений, текущие настройки"))
                includedLine(.textLines, String(localized: "Журнал Fenny — последние записи о работе (без текстов диктовок)"))
                includedLine(.warning,
                             session.report.crashReports.isEmpty
                             ? String(localized: "Отчётов о сбоях Fenny нет")
                             : String(localized: "Отчёты о сбоях Fenny: \(session.report.crashReports.count) (имя пользователя и пути убраны)"))
                excludedLine(String(localized: "Не попадает: звук, тексты диктовок, история, словарь, названия приложений"))
            }
            .padding(14)

            RowDivider().padding(.trailing, 16)

            VStack(alignment: .leading, spacing: 10) {
                SegmentedPicker(selection: $previewTab, items: previewTabs)
                preview
                    .frame(height: 160)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
                            .fill(Color.fennySurfaceSecondary)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous))
            }
            .padding(14)
        }
        .fennyCard()
    }

    private var previewTabs: [(PreviewTab, String)] {
        var tabs: [(PreviewTab, String)] = [(.summary, String(localized: "Сводка")), (.log, String(localized: "Журнал"))]
        if !session.report.crashReports.isEmpty {
            tabs.append((.crashes, String(localized: "Сбои (\(session.report.crashReports.count))")))
        }
        return tabs
    }

    private var previewText: String {
        switch previewTab {
        case .summary: session.summaryText
        case .log: session.logText
        case .crashes: session.report.crashReports.map { "=== \($0.fileName) ===\n\($0.text)" }.joined(separator: "\n\n")
        }
    }

    @ViewBuilder
    private var preview: some View {
        if snapshotMode {
            // ImageRenderer can't draw an NSTextView.
            Text(String(previewText.prefix(1_200)))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Color.fennyTextSecondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(10)
                .clipped()
        } else {
            ReadOnlyTextView(text: previewText)
        }
    }

    private func includedLine(_ icon: FennyIconName, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            FennyIcon(icon, size: 14)
                .foregroundStyle(Color.fennyText)
                .frame(width: 16)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
            Text(text)
                .font(.fennyCaption)
                .foregroundStyle(Color.fennyText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func excludedLine(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            FennyIcon(.lock, size: 14)
                .foregroundStyle(Color.fennyTextSecondary)
                .frame(width: 16)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
            Text(text)
                .font(.fennyCaption)
                .foregroundStyle(Color.fennyTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    session.sendByEmail()
                } label: {
                    HStack(spacing: 6) {
                        FennyIcon(.mail, size: 14)
                        Text(String(localized: "Отправить письмом"))
                    }
                }
                .buttonStyle(AccentButtonStyle(compact: true))
                if AppLinks.supportTelegram != nil {
                    Button {
                        session.openTelegram()
                    } label: {
                        HStack(spacing: 6) {
                            FennyIcon(.send, size: 14)
                            Text(String(localized: "Написать в Telegram"))
                        }
                    }
                    .buttonStyle(SoftButtonStyle(compact: true))
                }
                Spacer(minLength: 8)
                Button(String(localized: "Показать в Finder")) { session.showInFinder() }
                    .buttonStyle(SoftButtonStyle(compact: true))
                Button(String(localized: "Скопировать")) { session.copyText() }
                    .buttonStyle(SoftButtonStyle(compact: true))
            }
            Text(session.notice ?? String(localized: "Письмо на \(AppLinks.supportEmail) откроется в вашей почте с архивом во вложении — отправляете вы сами."))
                .font(.fennyCaption)
                .foregroundStyle(session.notice == nil ? Color.fennyTextTertiary : Color.fennyText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Scrollable, selectable monospaced text that stays fast with long logs and crash reports.
struct ReadOnlyTextView: NSViewRepresentable {
    var text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        if let textView = scroll.documentView as? NSTextView {
            textView.isEditable = false
            textView.isSelectable = true
            textView.drawsBackground = false
            textView.textContainerInset = NSSize(width: 8, height: 8)
            textView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            textView.textColor = .secondaryLabelColor
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? NSTextView, textView.string != text else { return }
        textView.string = text
        textView.scrollToBeginningOfDocument(nil)
    }
}
