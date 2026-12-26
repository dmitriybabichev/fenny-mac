import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import FennyCore

/// True while rendering debug snapshots; views may swap out things ImageRenderer can't draw.
private struct SnapshotModeKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var snapshotMode: Bool {
        get { self[SnapshotModeKey.self] }
        set { self[SnapshotModeKey.self] = newValue }
    }
}

/// Debug-only: `-FennySnapshotDir /path` renders every screen to PNG (2x) and quits.
/// Lets the UI be reviewed on an unattended Mac without screen-recording permission.
@MainActor
enum DebugSnapshots {
    static func runIfRequested(model: AppViewModel, windows: WindowsController) -> Bool {
        guard let dir = LaunchArguments.string("FennySnapshotDir"), !dir.isEmpty else { return false }
        let url = URL(fileURLWithPath: dir, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let suffix = LaunchArguments.string("FennyAppearance") == "dark" ? "-dark" : ""

        Task { @MainActor in
            // Let the mock settle (async permission updates) before rendering.
            try? await Task.sleep(for: .seconds(1.5))
            renderAll(model: model, windows: windows, into: url, suffix: suffix)
            #if DEBUG
            if LaunchArguments.string("FennySnapshotEntrance") != nil {
                await renderLearnedWordEntrance(model: model, into: url)
            }
            #endif
            NSApp.terminate(nil)
        }
        return true
    }

    private static func renderAll(model: AppViewModel, windows: WindowsController, into dir: URL, suffix: String) {
        // Settings tabs
        for tab in SettingsTab.allCases {
            SettingsSelection.shared.tab = tab
            // Taller than the real window so long tabs show in full (the window scrolls).
            let view = SettingsView(model: model, windows: windows, initialTab: tab)
                .frame(width: 780, height: tab == .about ? 1780 : tab == .general ? 1060 : tab == .insights ? 1180 : 760)
            save(view, to: dir.appendingPathComponent("settings-\(tab.rawValue)\(suffix).png"))
        }

        saveUninstallSheet(dir, suffix)

        // HUD: a word learned from a correction («Fenny  добавлено в словарь  Отменить»), and a very long word.
        for (name, old, new) in [("hud-learned-word", "Fanny", "Fenny"),
                                 ("hud-learned-word-long", "Kubernetes Controller", "Kubernetes-ControllerManagerOperator")] {
            let learned = LearnedWord(candidate: CorrectionCandidate(old: old, new: new),
                                      change: .createdEntry(entryID: UUID()))
            var countdown = UndoCountdown(duration: 8, now: Date().addingTimeInterval(-3))
            countdown.pause()
            let presentation = HUDPresentation()
            presentation.isVisible = true
            model.dictationState = .error(learned.message)
            model.hudNoticeAction = .undoLearnedWord(learned)
            model.hudNoticeCountdown = countdown
            // Wide enough for the emphasized pill (HUDMetrics) with its shadow.
            save(HUDView(model: model, presentation: presentation).frame(width: 560, height: 120),
                 to: dir.appendingPathComponent("\(name)\(suffix).png"))
            model.dictationState = .idle
        }

        // Onboarding steps (each renders one static frame of its illustration)
        renderOnboarding(model: model, into: dir, suffix: suffix)

        // Every line icon at menu, settings and illustration sizes.
        save(IconSheet(), to: dir.appendingPathComponent("icons\(suffix).png"))

        // Status item icon in every state, on a light and a dark menu bar (template tinted like macOS does)
        save(menuBarIconStrip(), to: dir.appendingPathComponent("menubar-icon\(suffix).png"))

        // Menu bar popover, plus the model-readiness variants
        save(MenuBarView(model: model, windows: windows).frame(width: 300),
             to: dir.appendingPathComponent("menu\(suffix).png"))
        let readyReadiness = model.asrReadiness
        model.asrReadiness = .preparing(firstTime: true)
        save(MenuBarView(model: model, windows: windows).frame(width: 300),
             to: dir.appendingPathComponent("menu-preparing\(suffix).png"))
        saveAbout(model, windows, "preparing", dir, suffix)
        model.asrReadiness = .failed(String(localized: "Файлы модели неполные. Удалите модель и скачайте заново."))
        saveAbout(model, windows, "failed", dir, suffix)
        let installedModels = model.models
        model.models = model.models.map { var row = $0; row.status = .downloading(progress: 0.42); return row }
        model.asrReadiness = .downloading
        saveAbout(model, windows, "downloading", dir, suffix)
        model.models = model.models.map { var row = $0; row.status = .notInstalled; return row }
        model.asrReadiness = .notInstalled
        save(MenuBarView(model: model, windows: windows).frame(width: 300),
             to: dir.appendingPathComponent("menu-nomodel\(suffix).png"))
        saveAbout(model, windows, "nomodel", dir, suffix)
        // Download failed: the row, the menu and the onboarding step offer «Повторить» / «Сообщить о проблеме».
        model.models = model.models.map { var row = $0; row.downloadFailure = .serverUnreachable; return row }
        saveAbout(model, windows, "download-failed", dir, suffix)
        save(MenuBarView(model: model, windows: windows).frame(width: 300),
             to: dir.appendingPathComponent("menu-download-failed\(suffix).png"))
        saveOnboarding(model, .models, "3-failed", dir, suffix)
        model.models = installedModels
        model.asrReadiness = readyReadiness

        // Acknowledgements opened
        save(settingsFrame(AboutSettingsView(model: model, updater: windows.updater, showsAcknowledgements: true), height: 2160),
             to: dir.appendingPathComponent("settings-about-licenses\(suffix).png"))

        // «Помогать улучшать Fenny»: what is sent, off and on
        save(settingsFrame(AboutSettingsView(model: model, updater: windows.updater, showsUsageDetails: true), height: 2160),
             to: dir.appendingPathComponent("settings-about-usage\(suffix).png"))
        let sharing = model.settings.shareUsageStatistics
        model.settings.shareUsageStatistics = true
        TelemetryService.shared.recordDictation(words: 12, speechSeconds: 5.1, handsFree: false, language: "ru", latencySeconds: 0.42)
        save(settingsFrame(UsageStatisticsCard(model: model, showsDetails: true), height: 760),
             to: dir.appendingPathComponent("settings-usage-on\(suffix).png"))
        model.settings.shareUsageStatistics = sharing

        // Problem report window and the after-crash prompt
        let report = DiagnosticsCollector.collect(model: model, origin: .menu)
        let session = ProblemReportSession(origin: .menu, report: report)
        let reportSize = ProblemReportView.windowSize
        save(ProblemReportView(session: session).frame(width: reportSize.width, height: reportSize.height),
             to: dir.appendingPathComponent("report\(suffix).png"))
        session.userDescription = String(localized: "Например: после нажатия fn ничего не происходит в Telegram.")
        session.notice = String(localized: "Письмо открыто в почте — проверьте и отправьте его.")
        save(ProblemReportView(session: session).frame(width: reportSize.width, height: reportSize.height),
             to: dir.appendingPathComponent("report-filled\(suffix).png"))
        save(CrashPromptView(onReport: {}, onDismiss: {}).background(Color.fennyBackground.opacity(0.4)),
             to: dir.appendingPathComponent("crash-prompt\(suffix).png"))

        // Statistics on a fresh install
        let sampleDays = InsightsService.sampleDays()
        InsightsService.shared.replaceAll([])
        save(SettingsView(model: model, windows: windows, initialTab: .insights).frame(width: 780, height: 760),
             to: dir.appendingPathComponent("settings-insights-empty\(suffix).png"))
        InsightsService.shared.replaceAll(sampleDays)

        // History not kept
        let retention = model.settings.historyRetention
        let history = model.history
        model.settings.historyRetention = .off
        model.history = []
        save(SettingsView(model: model, windows: windows, initialTab: .history).frame(width: 780, height: 760),
             to: dir.appendingPathComponent("settings-history-off\(suffix).png"))
        model.settings.historyRetention = retention
        model.history = history

        // Restart hint (Input Monitoring granted but applied only after relaunch)
        model.hotkeyNeedsRestart = true
        save(SettingsView(model: model, windows: windows, initialTab: .general).frame(width: 780, height: 760),
             to: dir.appendingPathComponent("settings-general-restart\(suffix).png"))
        let permissionsBeforeRestart = model.permissions
        model.permissions = PermissionsState(microphone: .granted, accessibility: .granted, inputMonitoring: .granted)
        saveOnboarding(model, .permissions, "1-restart", dir, suffix)
        model.permissions = permissionsBeforeRestart
        model.hotkeyNeedsRestart = false

        // fn is the dictation key but macOS still uses Globe for something: the hint shows.
        let fnFree = model.fnKeyIsFree
        let hotkey = model.settings.hotkey
        model.settings.hotkey = .fn
        model.fnKeyIsFree = false
        save(SettingsView(model: model, windows: windows, initialTab: .general).frame(width: 780, height: 760),
             to: dir.appendingPathComponent("settings-general-fn-busy\(suffix).png"))
        model.fnKeyIsFree = true
        save(SettingsView(model: model, windows: windows, initialTab: .general).frame(width: 780, height: 760),
             to: dir.appendingPathComponent("settings-general-fn-free\(suffix).png"))
        model.fnKeyIsFree = fnFree
        model.settings.hotkey = hotkey

        // Interface language changed, waiting for a relaunch (state only; nothing is stored).
        let launchLanguage = model.interfaceLanguage
        model.interfaceLanguage = launchLanguage == .en ? .ru : .en
        save(SettingsView(model: model, windows: windows, initialTab: .general).frame(width: 780, height: 760),
             to: dir.appendingPathComponent("settings-general-language\(suffix).png"))
        model.interfaceLanguage = launchLanguage

        // HUD states
        let presentation = HUDPresentation()
        presentation.isVisible = true
        let hudStates: [(String, DictationState)] = [
            ("recording", .recording(locked: false)),
            ("locked", .recording(locked: true)),
            ("transcribing", .transcribing),
            ("cleaning", .cleaning),
            ("error", .error(String(localized: "Не удалось распознать речь"))),
            // Esc during a recording: «Вернуть» for a few seconds.
            ("cancelled", .cancelled),
            // Longest message the HUD flashes: checks the pill width in every language.
            ("error-long", .error(String(localized: "Включите «Универсальный доступ»"))),
        ]
        // The undo ring part-way down (paused, so the snapshot is deterministic).
        var countdown = UndoCountdown(duration: 4, now: Date().addingTimeInterval(-1.5))
        countdown.pause()
        model.undoCountdown = countdown
        for (name, state) in hudStates {
            model.dictationState = state
            for i in 0..<AppViewModel.levelHistoryLength {
                model.audioLevel = Float(0.3 + 0.7 * abs(sin(Double(i) * 0.6)) * (0.5 + 0.5 * sin(Double(i) * 0.17)))
            }
            let view = HUDView(model: model, presentation: presentation).frame(width: 520, height: 120)
            save(view, to: dir.appendingPathComponent("hud-\(name)\(suffix).png"))
            // The menu header while recording says how to finish (release / press the key).
            if case .recording = state {
                save(MenuBarView(model: model, windows: windows).frame(width: 300),
                     to: dir.appendingPathComponent("menu-\(name)\(suffix).png"))
            }
        }
        model.dictationState = .idle
        model.undoCountdown = nil
    }

    /// «Удалить Fenny?» (a sheet in the app; ImageRenderer can't draw sheets, so it renders alone).
    private static func saveUninstallSheet(_ dir: URL, _ suffix: String) {
        save(UninstallConfirmSheet(onConfirm: {}, onCancel: {}, modelsSize: 864_000_000),
             to: dir.appendingPathComponent("settings-about-uninstall\(suffix).png"))
    }

    private static func saveAbout(_ model: AppViewModel, _ windows: WindowsController, _ name: String,
                                  _ dir: URL, _ suffix: String) {
        save(SettingsView(model: model, windows: windows, initialTab: .about).frame(width: 780, height: 1780),
             to: dir.appendingPathComponent("settings-about-\(name)\(suffix).png"))
    }

    /// A settings page alone, on the settings background (for pages longer than the window).
    private static func settingsFrame(_ page: some View, height: CGFloat) -> some View {
        page
            .padding(.horizontal, 32)
            .padding(.vertical, 32)
            .frame(width: 584, height: height, alignment: .topLeading)
            .background(Color.fennyBackground)
    }

    private static func saveOnboarding(_ model: AppViewModel, _ step: OnboardingStep, _ name: String,
                                       _ dir: URL, _ suffix: String) {
        let size = OnboardingView.windowSize
        save(OnboardingView(model: model, initialStep: step) {}.frame(width: size.width, height: size.height),
             to: dir.appendingPathComponent("onboarding-\(name)\(suffix).png"))
    }

    private static func renderOnboarding(model: AppViewModel, into dir: URL, suffix: String) {
        saveOnboarding(model, .welcome, "0", dir, suffix)
        saveOnboarding(model, .permissions, "1", dir, suffix)
        let permissions = model.permissions
        model.permissions = PermissionsState(microphone: .granted, accessibility: .granted, inputMonitoring: .granted)
        let hotkeyActive = model.hotkeyActive
        model.hotkeyActive = true
        saveOnboarding(model, .permissions, "1-done", dir, suffix)
        model.permissions = permissions
        model.hotkeyActive = hotkeyActive

        let fnFree = model.fnKeyIsFree
        model.fnKeyIsFree = false
        saveOnboarding(model, .fnKey, "2", dir, suffix)
        model.fnKeyIsFree = true
        saveOnboarding(model, .fnKey, "2-free", dir, suffix)
        model.fnKeyIsFree = fnFree

        // Models: mid-download (the resting frame users see), then the post-download states.
        let models = model.models
        let readiness = model.asrReadiness
        model.models = models.map { row in
            var row = row
            if row.recommended { row.status = .downloading(progress: 0.62) }
            return row
        }
        model.asrReadiness = .downloading
        saveOnboarding(model, .models, "3", dir, suffix)
        model.models = models
        model.asrReadiness = .preparing(firstTime: true)
        saveOnboarding(model, .models, "3-preparing", dir, suffix)
        model.asrReadiness = .ready
        saveOnboarding(model, .models, "3-ready", dir, suffix)
        model.asrReadiness = readiness

        saveOnboarding(model, .practice, "4", dir, suffix)
        model.dictationState = .recording(locked: false)
        for i in 0..<AppViewModel.levelHistoryLength {
            model.audioLevel = Float(0.3 + 0.7 * abs(sin(Double(i) * 0.6)) * (0.5 + 0.5 * sin(Double(i) * 0.17)))
        }
        saveOnboarding(model, .practice, "4-recording", dir, suffix)
        model.dictationState = .idle

        // The statistics question («Да, помогать» preselected), then the closing step.
        saveOnboarding(model, .improve, "5", dir, suffix)
        saveOnboarding(model, .done, "6", dir, suffix)
    }

    private static func menuBarIconStrip() -> some View {
        VStack(spacing: 0) {
            ForEach([false, true], id: \.self) { darkBar in
                HStack(spacing: 18) {
                    ForEach(MenuBarIcon.Badge.allCases, id: \.self) { badge in
                        Image(nsImage: MenuBarIcon.image(for: badge))
                            .renderingMode(.template)
                            .foregroundStyle(darkBar ? Color.white : Color.black.opacity(0.85))
                    }
                }
                .frame(width: 220, height: 24)
                .background(darkBar ? Color(white: 0.16) : Color(white: 0.93))
            }
        }
    }

    private static func save(_ view: some View, to url: URL) {
        let dark = LaunchArguments.string("FennyAppearance") == "dark"
        let renderer = ImageRenderer(
            content: view
                .environment(\.snapshotMode, true)
                .environment(\.colorScheme, dark ? .dark : .light)
        )
        renderer.scale = 2
        guard let cgImage = renderer.cgImage,
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            NSLog("Snapshot failed: \(url.lastPathComponent)")
            return
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        CGImageDestinationFinalize(destination)
    }
}

#if DEBUG
extension DebugSnapshots {
    /// `-FennySnapshotEntrance 1` (with `-FennySnapshotDir`): the learned-word notice's entrance through the real
    /// panel, captured from the panel's own layer at a few moments (`hud-learned-enter-<ms>.png`). Shows the
    /// HUD on screen for about a second; never captures the screen.
    fileprivate static func renderLearnedWordEntrance(model: AppViewModel, into dir: URL) async {
        let hud = HUDPanelController(model: model)
        let learned = LearnedWord(candidate: CorrectionCandidate(old: "Fanny", new: "Fenny"),
                                  change: .createdEntry(entryID: UUID()))
        model.dictationState = .error(learned.message)
        model.hudNoticeAction = .undoLearnedWord(learned)
        model.hudNoticeCountdown = UndoCountdown(duration: 8)
        let start = Date()
        for ms in [0, 40, 80, 120, 160, 200, 260, 340, 500] {
            let wait = Double(ms) / 1000 - Date().timeIntervalSince(start)
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard let panel = NSApp.windows.first(where: { $0 is HUDPanel }), let view = panel.contentView,
                  let layer = view.layer else { continue }
            let scale: CGFloat = 2
            let size = view.bounds.size
            guard let ctx = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
            // A light backdrop like the snapshots', so the dark capsule and its shadow read.
            ctx.setFillColor(CGColor(gray: 0.93, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale))
            ctx.translateBy(x: 0, y: size.height * scale)
            ctx.scaleBy(x: scale, y: -scale)
            (layer.presentation() ?? layer).render(in: ctx)
            guard let image = ctx.makeImage(),
                  let dest = CGImageDestinationCreateWithURL(dir.appendingPathComponent(String(format: "hud-learned-enter-%03d.png", ms)) as CFURL,
                                                             UTType.png.identifier as CFString, 1, nil) else { continue }
            CGImageDestinationAddImage(dest, image, nil)
            CGImageDestinationFinalize(dest)
        }
        model.dictationState = .idle
        try? await Task.sleep(for: .milliseconds(400))
        withExtendedLifetime(hud) {}
    }
}
#endif

/// Snapshot-only: the whole `FennyIconName` catalogue at 16, 24 and 48 pt.
private struct IconSheet: View {
    var body: some View {
        let columns = Array(repeating: GridItem(.fixed(118), spacing: 6), count: 6)
        LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
            ForEach(FennyIconName.allCases, id: \.self) { name in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .bottom, spacing: 8) {
                        FennyIcon(name, size: 16)
                        FennyIcon(name, size: 24)
                        FennyIcon(name, size: 48)
                    }
                    Text(name.rawValue).font(.system(size: 10)).foregroundStyle(Color.fennyTextSecondary)
                }
                .foregroundStyle(Color.fennyText)
            }
        }
        .padding(16)
        .frame(width: 16 * 2 + 6 * 118 + 5 * 6)
        .background(Color.fennyBackground)
    }
}
