import AppKit
import Foundation
import FennyCore
import FennyWhisperMLX

/// Boundary between the UI and the real modules. The view model forwards intents here;
/// the backend writes results back into the view model's state (it owns the truth).
@MainActor
protocol FennyBackend: AnyObject {
    /// Called once; the backend keeps a weak reference and populates initial state.
    func attach(to model: AppViewModel)

    // Models
    func downloadModel(id: String)
    func cancelDownload(id: String)
    func deleteModel(id: String)
    func retryModelPreparation()

    // Permissions
    func refreshPermissions()
    func requestPermission(_ kind: PermissionKind)
    func openPermissionSettings(_ kind: PermissionKind)

    // Settings / vocabulary / history
    func settingsDidChange(_ settings: AppSettings)
    func vocabularyDidChange(_ rows: [VocabularyRow])
    func clearHistory()
    func deleteHistoryItem(id: UUID)
    /// History + caches (not vocabulary, settings or models).
    func deleteHistoryAndCaches()
    /// Stops a hands-free recording from the HUD's stop button (same as tapping the key again).
    func stopDictation()
    func cancelDictation()
    /// HUD «Вернуть»: transcribe the just-cancelled recording into the app it was started in.
    func recoverCancelledDictation()
    /// Mouse over the HUD after Esc: the «Вернуть» countdown pauses (false: it continues).
    func setUndoOfferPaused(_ paused: Bool)
    /// «Вставить последнюю диктовку» (menu or ⌃⌥V): the cancelled recording still in memory, or the
    /// last result again, into the app in front now. `fromMenu`: focus first goes back to that app.
    func pasteLastDictation(fromMenu: Bool)

    /// The button on a HUD notice was clicked.
    func performHUDNoticeAction(_ action: HUDNoticeAction)

    /// App is quitting: stop recording/processing and release system resources.
    func willTerminate()
}

/// The button a HUD notice can offer.
enum HUDNoticeAction: Equatable, Sendable {
    /// «Отменить»: take back a word Fenny just learned from the user's fix («Fenny добавлено в словарь»).
    case undoLearnedWord(LearnedWord)

    var title: String {
        switch self {
        case .undoLearnedWord: String(localized: "Отменить")
        }
    }
}

/// A word learned from a correction: the pair shown in the HUD and exactly what went into the vocabulary.
struct LearnedWord: Equatable, Sendable {
    var candidate: CorrectionCandidate
    var change: VocabularyLearnChange

    /// Longest word shown as is; a longer one is cut with «…» so the pill stays compact.
    static let shownLimit = 16

    static func shortened(_ word: String) -> String {
        word.count > shownLimit ? String(word.prefix(shownLimit - 1)) + "…" : word
    }

    /// The notice's text as one line (the HUD lays it out in parts; also its accessibility label).
    var message: String {
        String(localized: "\(Self.shortened(candidate.new)) добавлено в словарь")
    }
}

extension FennyBackend {
    func willTerminate() {}
    func stopDictation() {}
    func cancelDictation() {}
    func recoverCancelledDictation() {}
    func setUndoOfferPaused(_ paused: Bool) {}
    func pasteLastDictation(fromMenu: Bool) {}
    func deleteHistoryAndCaches() { clearHistory() }
    func performHUDNoticeAction(_ action: HUDNoticeAction) {}
}

// MARK: - Mock

/// Simulates downloads, permissions and a dictation cycle so every screen can be previewed
/// without microphone, models or hotkeys.
@MainActor
final class MockBackend: FennyBackend {
    private weak var model: AppViewModel?
    private var downloadTasks: [String: Task<Void, Never>] = [:]
    private var demoTask: Task<Void, Never>?

    func attach(to model: AppViewModel) {
        self.model = model
        model.models = [
            // Same id and size as the real default model, so previews and snapshots never drift from the app.
            ModelRow(id: MLXWhisperModelManager.defaultModelID, title: "Whisper Turbo",
                     sizeBytes: MLXWhisperModelManager.catalog.first { $0.id == MLXWhisperModelManager.defaultModelID }?
                         .approximateSize ?? 0,
                     status: .installed, recommended: true),
        ]
        model.asrReadiness = Self.mockReadiness
        model.permissions = PermissionsState(microphone: .granted, accessibility: .denied, inputMonitoring: .unknown)
        model.history = Self.sampleHistory
        model.vocabulary = Self.englishUI ? [
            VocabularyRow(canonical: "Kubernetes", spokenForms: ["cooper netties", "kuber"]),
            VocabularyRow(canonical: "useEffect", spokenForms: ["use effect"]),
            VocabularyRow(canonical: "Claude Code", spokenForms: ["cloud code"]),
            VocabularyRow(canonical: "PostgreSQL", spokenForms: ["postgres", "post gress"]),
        ] : [
            VocabularyRow(canonical: "Kubernetes", spokenForms: ["кубернетис", "кубер"]),
            VocabularyRow(canonical: "useEffect", spokenForms: ["юз эффект", "юзэффект"]),
            VocabularyRow(canonical: "Claude Code", spokenForms: ["клод код"]),
            VocabularyRow(canonical: "PostgreSQL", spokenForms: ["постгрес", "постгре"]),
        ]
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            self?.model?.permissions.inputMonitoring = .denied
        }
    }

    /// `-FennyMockReadiness preparing|firstTime|notInstalled|downloading|failed` for screenshots.
    static var mockReadiness: ASRReadiness {
        switch LaunchArguments.string("FennyMockReadiness") {
        case "preparing": .preparing(firstTime: false)
        case "firstTime": .preparing(firstTime: true)
        case "notInstalled": .notInstalled
        case "downloading": .downloading
        case "failed": .failed(String(localized: "Файлы модели неполные — удалите и загрузите заново."))
        default: .ready
        }
    }

    // MARK: Models

    func downloadModel(id: String) {
        guard let model, let index = model.models.firstIndex(where: { $0.id == id }) else { return }
        model.models[index].status = .downloading(progress: 0)
        downloadTasks[id]?.cancel()
        downloadTasks[id] = Task { [weak self] in
            var progress = 0.0
            while progress < 1, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(120))
                progress = min(1, progress + Double.random(in: 0.01...0.035))
                guard let model = self?.model,
                      let i = model.models.firstIndex(where: { $0.id == id }) else { return }
                model.models[i].status = .downloading(progress: progress)
            }
            guard !Task.isCancelled, let self else { return }
            self.setStatus(id, .installed)
            self.downloadTasks[id] = nil
        }
    }

    func cancelDownload(id: String) {
        downloadTasks[id]?.cancel()
        downloadTasks[id] = nil
        setStatus(id, .notInstalled)
    }

    func deleteModel(id: String) {
        setStatus(id, .notInstalled)
    }

    func retryModelPreparation() {
        model?.asrReadiness = .ready
    }

    private func setStatus(_ id: String, _ status: ModelStatus) {
        guard let model, let i = model.models.firstIndex(where: { $0.id == id }) else { return }
        model.models[i].status = status
    }

    // MARK: Permissions

    func refreshPermissions() {
        guard let model else { return }
        for kind in PermissionKind.allCases where model.permissions[kind] == .unknown {
            model.permissions[kind] = .denied
        }
    }

    func requestPermission(_ kind: PermissionKind) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.8))
            self?.model?.permissions[kind] = .granted
        }
    }

    func openPermissionSettings(_ kind: PermissionKind) {
        let pane: String
        switch kind {
        case .microphone: pane = "Privacy_Microphone"
        case .accessibility: pane = "Privacy_Accessibility"
        case .inputMonitoring: pane = "Privacy_ListenEvent"
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
        // Pretend the user granted it while System Settings was open.
        requestPermission(kind)
    }

    // MARK: Settings / vocabulary / history

    func settingsDidChange(_ settings: AppSettings) {
        if !settings.historyEnabled { model?.history.removeAll() }
    }

    func vocabularyDidChange(_ rows: [VocabularyRow]) {}

    func clearHistory() {
        model?.history.removeAll()
    }

    func deleteHistoryItem(id: UUID) {
        model?.history.removeAll { $0.id == id }
    }

    // MARK: Demo dictation

    /// One full cycle: recording (with fake levels) → transcribing → cleaning → inserting → idle.
    func runDictationCycle(locked: Bool = false, seconds: Double = 3.2, failWith error: String? = nil) async {
        guard let model else { return }
        model.dictationState = .recording(locked: locked)
        let frames = Int(seconds * 30)
        var phase = 0.0
        for frame in 0..<frames {
            guard !Task.isCancelled else { return }
            phase += 0.21
            let envelope = 0.55 + 0.45 * sin(Double(frame) / 11.0)
            let level = max(0, min(1, envelope * (0.35 + 0.65 * abs(sin(phase))) + Double.random(in: -0.08...0.08)))
            model.audioLevel = Float(level)
            try? await Task.sleep(for: .milliseconds(33))
        }
        model.audioLevel = 0
        model.dictationState = .transcribing
        try? await Task.sleep(for: .milliseconds(900))
        if let error {
            model.dictationState = .error(error)
            try? await Task.sleep(for: .seconds(2.4))
            model.dictationState = .idle
            return
        }
        model.dictationState = .cleaning
        try? await Task.sleep(for: .milliseconds(650))
        model.dictationState = .inserting
        try? await Task.sleep(for: .milliseconds(220))
        let row = HistoryRow(date: .now, text: Self.sampleTexts.randomElement()!,
                             rawText: nil, appName: "Claude Code", duration: seconds)
        if model.settings.historyEnabled { model.history.insert(row, at: 0) }
        model.dictationState = .idle
    }

    func recoverCancelledDictation() {
        guard let model, model.dictationState == .cancelled else { return }
        Task { [weak self] in
            model.dictationState = .transcribing
            try? await Task.sleep(for: .milliseconds(700))
            model.dictationState = .inserting
            try? await Task.sleep(for: .milliseconds(200))
            if self != nil { model.dictationState = .idle }
        }
    }

    // MARK: HUD scenarios (`-FennyHUDScenario all|<name>,<name>`)

    /// Mock «stop» / «cancel» / undo-offer: the same state sequence the real controller produces, so the
    /// HUD's transitions can be recorded and checked without a microphone.
    private var scenarioRecording = false
    private var undoExpiry: Task<Void, Never>?

    func stopDictation() { scenarioRecording = false }

    func cancelDictation() {
        guard let model, case .recording = model.dictationState else { return }
        scenarioRecording = false
        model.audioLevel = 0
        model.undoCountdown = UndoCountdown(duration: 4)
        model.dictationState = .cancelled
        scheduleUndoExpiry()
    }

    func setUndoOfferPaused(_ paused: Bool) {
        guard let model, model.dictationState == .cancelled, var countdown = model.undoCountdown,
              countdown.isPaused != paused else { return }
        if paused { countdown.pause() } else { countdown.resume() }
        model.undoCountdown = countdown
        scheduleUndoExpiry()
    }

    private func scheduleUndoExpiry() {
        undoExpiry?.cancel()
        guard let model, let countdown = model.undoCountdown, !countdown.isPaused else { return }
        let delay = countdown.remaining()
        undoExpiry = Task {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, model.dictationState == .cancelled else { return }
            model.dictationState = .idle
        }
    }

    func performHUDNoticeAction(_ action: HUDNoticeAction) { dismissHUDNotice() }

    func dismissHUDNotice() {
        if let model, case .error = model.dictationState { model.dictationState = .idle }
    }

    /// Records until `seconds` pass or `stopDictation()` / `cancelDictation()`.
    private func scenarioRecord(locked: Bool, seconds: Double) async {
        guard let model else { return }
        scenarioRecording = true
        model.dictationState = .recording(locked: locked)
        var phase = 0.0
        let end = Date().addingTimeInterval(seconds)
        while scenarioRecording, Date() < end, !Task.isCancelled {
            phase += 0.21
            model.audioLevel = Float(max(0, min(1, 0.4 + 0.5 * abs(sin(phase)))))
            try? await Task.sleep(for: .milliseconds(33))
        }
        scenarioRecording = false
        model.audioLevel = 0
    }

    private func scenarioProcess() async {
        guard let model else { return }
        model.dictationState = .transcribing
        try? await Task.sleep(for: .milliseconds(800))
        model.dictationState = .inserting
        try? await Task.sleep(for: .milliseconds(150))
        model.dictationState = .idle
    }

    private func scenarioNotice(_ message: String, action: HUDNoticeAction? = nil,
                                countdown: Double? = nil) {
        guard let model else { return }
        model.dictationState = .error(message)
        model.hudNoticeAction = action
        if let countdown { model.hudNoticeCountdown = UndoCountdown(duration: countdown) }
    }

    private func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    static let hudScenarioNames = ["hold", "done", "cancel", "undo", "cancel-new", "error", "word", "word-undo",
                                   "esc", "locked", "silence"]

    /// Each scenario prints `HUD <name> <step> <t>` to stdout (seconds since start) so recorded frames can be
    /// matched to steps.
    func runHUDScenarios(_ names: [String]) {
        demoTask?.cancel()
        demoTask = Task { [weak self] in
            let start = Date()
            func mark(_ name: String, _ step: String) {
                print(String(format: "HUD %@ %@ %.2f", name, step, Date().timeIntervalSince(start)))
                fflush(stdout)
            }
            await self?.pause(1.5)
            for name in names {
                guard let self, !Task.isCancelled else { return }
                mark(name, "begin")
                switch name {
                case "hold": // hold fn, release
                    await self.scenarioRecord(locked: false, seconds: 1.5)
                    await self.scenarioProcess()
                case "done": // hands-free, ✓
                    Task { [weak self] in await self?.pause(1.5); mark(name, "click-done"); self?.stopDictation() }
                    await self.scenarioRecord(locked: true, seconds: 30)
                    await self.scenarioProcess()
                case "cancel": // hands-free, ×, the offer runs out
                    Task { [weak self] in await self?.pause(1.5); mark(name, "click-cancel"); self?.cancelDictation() }
                    await self.scenarioRecord(locked: true, seconds: 30)
                    await self.pause(4.5)
                case "undo": // hands-free, ×, «Вернуть»
                    Task { [weak self] in await self?.pause(1.5); mark(name, "click-cancel"); self?.cancelDictation() }
                    await self.scenarioRecord(locked: true, seconds: 30)
                    await self.pause(1.5)
                    mark(name, "click-undo")
                    if self.model?.dictationState == .cancelled { await self.scenarioProcess() }
                case "cancel-new": // ×, then a new recording replaces the offer
                    Task { [weak self] in await self?.pause(1.5); mark(name, "click-cancel"); self?.cancelDictation() }
                    await self.scenarioRecord(locked: true, seconds: 30)
                    await self.pause(1.2)
                    mark(name, "new-recording")
                    self.undoExpiry?.cancel()
                    await self.scenarioRecord(locked: false, seconds: 1.2)
                    await self.scenarioProcess()
                case "error": // nothing recognized
                    await self.scenarioRecord(locked: false, seconds: 1.2)
                    self.model?.dictationState = .transcribing
                    await self.pause(0.6)
                    self.scenarioNotice(String(localized: "Не удалось распознать речь"))
                    await self.pause(3)
                    self.model?.dictationState = .idle
                case "word", "word-undo": // a fix learned after an inserted dictation
                    await self.scenarioRecord(locked: false, seconds: 1.2)
                    await self.scenarioProcess()
                    await self.pause(1.0)
                    let learned = LearnedWord(candidate: CorrectionCandidate(old: "Fanny", new: "Fenny"),
                                              change: .createdEntry(entryID: UUID()))
                    mark(name, "learned")
                    self.scenarioNotice(learned.message, action: .undoLearnedWord(learned), countdown: 5)
                    await self.pause(name == "word" ? 5 : 1.5)
                    mark(name, name == "word" ? "expired" : "click-undo")
                    self.model?.dictationState = .idle
                case "silence": // hands-free recording that hears nothing: the idle wave
                    self.model?.dictationState = .recording(locked: true)
                    for _ in 0..<150 { self.model?.audioLevel = 0; await self.pause(1.0 / 30) }
                    self.model?.dictationState = .idle
                case "locked": // hands-free, no clicks: for checking hover hints by hand
                    await self.scenarioRecord(locked: true, seconds: 8)
                    await self.scenarioProcess()
                case "esc": // Esc while holding: the offer appears without a click
                    Task { [weak self] in await self?.pause(1.2); mark(name, "esc"); self?.cancelDictation() }
                    await self.scenarioRecord(locked: false, seconds: 30)
                    await self.pause(4.5)
                default:
                    mark(name, "unknown")
                }
                mark(name, "end")
                await self.pause(1.0)
            }
            mark("all", "done")
            NSApp.terminate(nil)
        }
    }

    func pasteLastDictation(fromMenu: Bool) {
        guard let model, model.history.first != nil else { return }
        Task {
            model.dictationState = .inserting
            try? await Task.sleep(for: .milliseconds(250))
            model.dictationState = .idle
        }
    }

    /// Loops through HUD states forever (for `-FennyDemoHUD YES`).
    func startDemoLoop() {
        demoTask?.cancel()
        demoTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.runDictationCycle(locked: false)
                try? await Task.sleep(for: .seconds(1.2))
                await self?.runDictationCycle(locked: true, seconds: 4)
                try? await Task.sleep(for: .seconds(1.2))
                await self?.runDictationCycle(seconds: 1.6, failWith: String(localized: "Не удалось распознать речь"))
                try? await Task.sleep(for: .seconds(1.6))
            }
        }
    }

    func stopDemoLoop() {
        demoTask?.cancel()
        demoTask = nil
    }

    // MARK: Sample data

    /// Sample dictations follow the UI language so screenshots read naturally in either one.
    private static var englishUI: Bool { Bundle.main.preferredLocalizations.first == "en" }

    private static var sampleTexts: [String] { englishUI ? sampleTextsEnglish : sampleTextsRussian }

    private static let sampleTextsEnglish = [
        "Refactor the useEffect in the Sidebar component and commit to main.",
        "Add a migration for the users table: a last_seen_at column with an index.",
        "Write a test for FidelityGuard: output length at most 1.3× the input.",
        "Check why the Kubernetes pod restarts after a deploy.",
    ]

    private static let sampleTextsRussian = [
        "Сделай рефакторинг useEffect в компоненте Sidebar и закоммить в main.",
        "Добавь миграцию для таблицы users: поле last_seen_at с индексом.",
        "Напиши тест на FidelityGuard: длина выхода не больше 1,3 от входа.",
        "Проверь, почему Kubernetes под рестартится после деплоя.",
    ]

    private static var sampleHistory: [HistoryRow] {
        let now = Date.now
        return [
            HistoryRow(date: now.addingTimeInterval(-180), text: sampleTexts[0], appName: "Claude Code", duration: 6.4),
            HistoryRow(date: now.addingTimeInterval(-2_700), text: sampleTexts[1], appName: "Cursor", duration: 7.1),
            HistoryRow(date: now.addingTimeInterval(-9_000), text: sampleTexts[2], appName: "Terminal", duration: 5.8),
            HistoryRow(date: now.addingTimeInterval(-86_400 * 1.2), text: sampleTexts[3], appName: "Slack", duration: 4.9),
        ]
    }
}
