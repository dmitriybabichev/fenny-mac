import AppKit
import Foundation
import Observation
import FennyCore
import FennyWhisperMLX

/// Where «Сообщить о проблеме» was opened from (goes into the report).
enum ProblemReportOrigin: String, Sendable {
    case menu, settings, downloadError, modelError, crash
}

/// Builds the problem report on this Mac from what the app already knows. Never touches audio,
/// dictated text, history or vocabulary.
@MainActor
enum DiagnosticsCollector {
    static let logLineCount = 300
    static let maxCrashReports = 3
    /// Only recent crashes are relevant to a report.
    static let crashWindow: TimeInterval = 30 * 24 * 60 * 60

    static func collect(model: AppViewModel, origin: ProblemReportOrigin, now: Date = Date()) -> DiagnosticsReport {
        let s = model.settings
        let yes = String(localized: "да"), no = String(localized: "нет")
        func flag(_ value: Bool) -> String { value ? yes : no }

        var modelItems: [DiagnosticsReport.Item] = []
        if let row = model.speechModel {
            modelItems.append(.init(String(localized: "Модель"), row.id))
            let status: String = switch row.status {
            case .installed: String(localized: "скачана · \(row.sizeText)")
            case .notInstalled: String(localized: "не скачана")
            case .downloading(let p): String(localized: "скачивается · \(Int(p * 100))%")
            }
            modelItems.append(.init(String(localized: "Состояние"), status))
            if let failure = row.downloadFailure {
                modelItems.append(.init(String(localized: "Ошибка загрузки"), failure.code))
            }
        } else {
            modelItems.append(.init(String(localized: "Модель"), "—"))
        }
        modelItems.append(.init(String(localized: "Готовность"), readiness(model.asrReadiness)))
        if let free = SystemInfo.freeDiskSpace(at: FennyPaths.models) {
            modelItems.append(.init(String(localized: "Свободно на диске"),
                                    ByteCountFormatter.string(fromByteCount: free, countStyle: .file)))
        }

        // «The tap was created» doesn't mean the key works:
        // it is judged from what the tap delivered (`HotkeySnapshot.verdict`).
        let hotkey = model.hotkeyReport?()
        let hotkeyVerdict = hotkey?.verdict ?? flag(model.hotkeyActive)

        var sections: [DiagnosticsReport.Section] = [
            .init(title: String(localized: "Приложение"), items: [
                .init(String(localized: "Версия"), model.appVersion),
                .init(String(localized: "Язык интерфейса"), SystemInfo.interfaceLanguage),
                .init(String(localized: "Установлено в"), installLocation),
                .init(String(localized: "Откуда отчёт"), origin.rawValue),
            ]),
            .init(title: "Mac", items: [
                .init("macOS", SystemInfo.macOSVersion),
                .init(String(localized: "Модель Mac"), SystemInfo.modelIdentifier),
                .init(String(localized: "Процессор"), SystemInfo.chip),
                .init(String(localized: "Память"), ByteCountFormatter.string(fromByteCount: SystemInfo.memoryBytes, countStyle: .memory)),
            ]),
            .init(title: String(localized: "Распознавание речи"), items: modelItems),
            .init(title: String(localized: "Разрешения"), items: PermissionKind.allCases.map {
                .init($0.title, model.permissions[$0].title)
            } + [
                .init(String(localized: "Клавиша диктовки работает"), hotkeyVerdict),
                .init(String(localized: "Нужен перезапуск"), flag(model.hotkeyNeedsRestart)),
                .init(String(localized: "fn свободна"), model.fnKeyIsFree.map(flag) ?? "?"),
                // Direct HAL unit or the AVAudioEngine fallback (counts since launch; no device names).
                .init(String(localized: "Захват звука"), model.captureReport?() ?? "?"),
            ]),
            .init(title: String(localized: "Настройки"), items: [
                .init(String(localized: "Клавиша"), s.hotkey.rawValue),
                .init(String(localized: "Режим"), s.mode.rawValue),
                .init(String(localized: "Языки речи"), s.languages.map(\.rawValue).joined(separator: ", ")),
                .init(String(localized: "Приводить текст в порядок"), flag(s.cleanupEnabled)),
                .init(String(localized: "Восстанавливать буфер обмена"), flag(s.restoreClipboard)),
                .init(String(localized: "Звуки"), flag(s.soundsEnabled)),
                // The mode only, never which device: a device name can carry the user's name.
                .init(String(localized: "Микрофон"), s.microphone.reportLabel),
                .init(String(localized: "Хранить историю"), s.historyRetention.rawValue),
                .init(String(localized: "Тема"), s.theme.rawValue),
                .init(String(localized: "Запускать при входе"), flag(s.launchAtLogin)),
                .init(String(localized: "Помогать улучшать Fenny"), flag(s.shareUsageStatistics)),
            ]),
        ]
        if let hotkey { sections.insert(hotkey.section, at: 4) }

        let crashes = CrashReportScanner.find(since: now.addingTimeInterval(-crashWindow), limit: maxCrashReports)
            .compactMap { file -> DiagnosticsReport.CrashAttachment? in
                guard let text = try? String(contentsOf: file.url, encoding: .utf8) else { return nil }
                return .init(fileName: file.fileName, text: CrashReportSanitizer.sanitize(text))
            }

        return DiagnosticsReport(createdAt: now, sections: sections,
                                 logLines: FennyLog.shared.tail(logLineCount).map { CrashReportSanitizer.sanitize($0) },
                                 crashReports: crashes)
    }

    /// Coarse on purpose (no user paths): enough to spot a copy run from Downloads or a DMG.
    private static var installLocation: String {
        let path = Bundle.main.bundleURL.path
        if path.contains("/AppTranslocation/") { return "translocated (quarantined copy)" }
        if path.hasPrefix("/Applications/") { return "/Applications" }
        if path.hasPrefix("/Volumes/") { return "disk image / external volume" }
        if path.hasPrefix(NSHomeDirectory() + "/Applications/") { return "~/Applications" }
        return "other"
    }

    private static func readiness(_ r: ASRReadiness) -> String {
        switch r {
        case .notInstalled: "notInstalled"
        case .downloading: "downloading"
        case .preparing(let first): first ? "preparing (first time)" : "preparing"
        case .ready: "ready"
        case .failed(let message): "failed: \(CrashReportSanitizer.sanitize(message))"
        }
    }
}

/// State of one «Сообщить о проблеме» window: the report, the user's note, and the ways to send it.
/// Fenny itself never uploads the report; mail, Telegram or Finder do, when the user acts.
@MainActor
@Observable
final class ProblemReportSession {
    let origin: ProblemReportOrigin
    /// Shown in the window; collected again (log tail, hotkey state) whenever the report is sent, saved
    /// or copied, so what happened while the user typed the description is in it.
    private(set) var report: DiagnosticsReport
    var userDescription = ""
    /// Shown under the buttons after an action ("Архив показан в Finder…").
    var notice: String?

    @ObservationIgnored private var zipURL: URL?
    @ObservationIgnored private let collect: @MainActor () -> DiagnosticsReport?

    init(model: AppViewModel, origin: ProblemReportOrigin) {
        self.origin = origin
        report = DiagnosticsCollector.collect(model: model, origin: origin)
        collect = { [weak model] in model.map { DiagnosticsCollector.collect(model: $0, origin: origin) } }
    }

    /// For snapshots.
    init(origin: ProblemReportOrigin, report: DiagnosticsReport) {
        self.origin = origin
        self.report = report
        collect = { nil }
    }

    /// Re-collects the report right before it leaves the window (send, save, copy).
    private func refreshReport() {
        if let fresh = collect() { report = fresh }
    }

    var summaryText: String {
        var r = report
        r.userDescription = userDescription
        return r.summaryText(descriptionTitle: String(localized: "Что случилось"),
                             logTitle: String(localized: "Журнал Fenny"),
                             crashTitle: String(localized: "Отчёты о сбоях"))
    }

    var logText: String { report.logLines.isEmpty ? String(localized: "Журнал пуст.") : report.logLines.joined(separator: "\n") }

    var subject: String { String(localized: "Fenny \(SystemInfo.appVersion) (\(SystemInfo.appBuild)): проблема") }

    /// The report's temporary folder (shown in Finder by «Показать в Finder»). Holds only the latest archive;
    /// removed when Fenny quits (`removeTemporaryFiles`). Never sent anywhere by Fenny itself.
    static var folder: URL { FileManager.default.temporaryDirectory.appending(path: "\(Product.folderName) Reports", directoryHint: .isDirectory) }

    /// Fenny's report archives.
    static func removeTemporaryFiles() {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Writes the zip with the current description (each action gets a fresh one; earlier archives go).
    func makeZip() -> URL? {
        refreshReport()
        let dir = Self.folder
        Self.removeTemporaryFiles()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            var r = report
            r.userDescription = userDescription
            zipURL = try r.writeZip(to: dir, summary: summaryText)
            return zipURL
        } catch {
            FennyLog.shared.error("Problem report: zip failed: \(ErrorCode.code(for: error))")
            notice = String(localized: "Не удалось собрать архив. Скопируйте текст отчёта вместо него.")
            return nil
        }
    }

    // MARK: Actions

    /// Mail.app (or the default mail client) with the zip attached; mailto: without it if that fails.
    func sendByEmail() {
        FennyLog.shared.info("Problem report: email (\(origin.rawValue))")
        let zip = makeZip()
        let body = String(localized: "Опишите, что случилось:") + "\n\n" + userDescription + "\n\n— \n" +
            String(localized: "Диагностика Fenny во вложении.")
        if let service = NSSharingService(named: .composeEmail) {
            service.recipients = [AppLinks.supportEmail]
            service.subject = subject
            let items: [Any] = zip.map { [body, $0] } ?? [body]
            if service.canPerform(withItems: items) {
                service.perform(withItems: items)
                notice = String(localized: "Письмо открыто в почте — проверьте и отправьте его.")
                return
            }
        }
        // No mail account set up: plain mailto: (can't attach), and the zip in Finder to attach by hand.
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = AppLinks.supportEmail
        let shortBody = String((body + "\n\n" + summaryText).prefix(1_500))
        components.queryItems = [URLQueryItem(name: "subject", value: subject), URLQueryItem(name: "body", value: shortBody)]
        if let url = components.url { NSWorkspace.shared.open(url) }
        if let zip { NSWorkspace.shared.activateFileViewerSelecting([zip]) }
        notice = String(localized: "Приложите к письму архив — он показан в Finder.")
    }

    func openTelegram() {
        guard let url = AppLinks.supportTelegram else { return }
        FennyLog.shared.info("Problem report: telegram (\(origin.rawValue))")
        if let zip = makeZip() { NSWorkspace.shared.activateFileViewerSelecting([zip]) }
        NSWorkspace.shared.open(url)
        notice = String(localized: "Перетащите архив из Finder в чат поддержки и опишите проблему.")
    }

    func showInFinder() {
        if let zip = makeZip() {
            NSWorkspace.shared.activateFileViewerSelecting([zip])
            notice = String(localized: "Архив показан в Finder.")
        }
    }

    func copyText() {
        refreshReport()
        let text = summaryText + "\n\n--- fenny.log ---\n" + logText
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        notice = String(localized: "Текст отчёта скопирован (без файлов сбоев).")
    }
}
