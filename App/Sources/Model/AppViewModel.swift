import AppKit
import Foundation
import Observation
import FennyCore

/// Single source of truth for every screen. Views read state and call intents;
/// the backend fills state. Nothing here knows about audio, models or hotkeys.
@MainActor
@Observable
final class AppViewModel {
    // MARK: State

    var dictationState: DictationState = .idle {
        // A notice's button belongs to that one message: set `hudNoticeAction` after the state.
        didSet {
            if hudNoticeAction != nil { hudNoticeAction = nil }
            if hudNoticeHovered { hudNoticeHovered = false }
            if hudNoticeCountdown != nil { hudNoticeCountdown = nil }
        }
    }
    /// While `.cancelled`: how long «Вернуть» stays offered (the HUD draws it draining).
    var undoCountdown: UndoCountdown?
    /// While `.error`: a button next to the message («Отменить» after a learned word). Cleared
    /// whenever `dictationState` changes.
    var hudNoticeAction: HUDNoticeAction?
    /// The mouse is over the HUD notice: it stays up until the mouse leaves.
    var hudNoticeHovered = false {
        // A notice with a countdown («Отменить» after a learned word) stands still while hovered.
        didSet {
            guard hudNoticeHovered != oldValue, var countdown = hudNoticeCountdown else { return }
            if hudNoticeHovered { countdown.pause() } else { countdown.resume() }
            hudNoticeCountdown = countdown
        }
    }
    /// While `.error` with a countdown notice: how long its button stays (the HUD draws the ring). Cleared
    /// whenever `dictationState` changes.
    var hudNoticeCountdown: UndoCountdown?

    /// Normalized RMS 0...1; pushing a level also appends to `audioLevelHistory`.
    var audioLevel: Float = 0 {
        didSet {
            audioLevelHistory.append(audioLevel)
            if audioLevelHistory.count > Self.levelHistoryLength {
                audioLevelHistory.removeFirst(audioLevelHistory.count - Self.levelHistoryLength)
            }
        }
    }
    private(set) var audioLevelHistory: [Float] = []
    static let levelHistoryLength = 48

    var models: [ModelRow] = []
    /// Can the active speech model take a dictation right now (loaded + warmed up)?
    var asrReadiness: ASRReadiness = .notInstalled
    var permissions = PermissionsState() {
        didSet { if permissions != oldValue { continueGuidedPermissions(after: oldValue) } }
    }
    /// Permissions say "granted" but the keyboard tap still can't be created: macOS applies
    /// Input Monitoring to a running process only after it restarts.
    var hotkeyNeedsRestart = false
    /// The global keyboard tap is live (the dictation key will be noticed).
    var hotkeyActive = false
    /// Settings › Основное: does Fenny see the dictation key right now (polled while shown; set by the backend).
    @ObservationIgnored var hotkeyKeyCheck: (() -> HotkeyKeyCheck?)?
    /// The dictation-key part of the problem report, taken when it is sent (set by the backend).
    @ObservationIgnored var hotkeyReport: (() -> HotkeyReport?)?
    /// Which capture path dictations used since launch (direct / fallback), for the problem report.
    @ObservationIgnored var captureReport: (() -> String)?
    /// Onboarding walks through the permissions one by one: asks, opens the right System Settings
    /// pane, notices the switch flip and moves on by itself.
    private(set) var guidedPermissionFlow = false
    /// fn (Globe) is set to "Do Nothing" in System Settings › Keyboard. nil = unknown.
    var fnKeyIsFree: Bool?
    /// Microphones connected right now other than the Mac's own, for Settings › «Микрофон» (kept current by the backend).
    var microphones: [MicrophoneOption] = []
    /// Brings the onboarding window back over System Settings (set by WindowsController).
    @ObservationIgnored var bringOnboardingToFront: (() -> Void)?
    /// Opens «Сообщить о проблеме» (set by WindowsController).
    @ObservationIgnored var openProblemReport: ((ProblemReportOrigin) -> Void)?
    var history: [HistoryRow] = []
    var vocabulary: [VocabularyRow] = [] {
        didSet { if vocabulary != oldValue { backend?.vocabularyDidChange(vocabulary) } }
    }

    var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            if settings.theme != oldValue.theme { Self.applyTheme(settings.theme) }
            if settings.shareUsageStatistics != oldValue.shareUsageStatistics {
                TelemetryService.shared.setEnabled(settings.shareUsageStatistics)
            }
            Self.persist(settings)
            backend?.settingsDidChange(settings)
        }
    }

    /// UI language picked in Settings; takes effect after a relaunch.
    var interfaceLanguage: InterfaceLanguage = InterfaceLanguage.stored
    /// The choice this process was launched with.
    @ObservationIgnored let launchInterfaceLanguage = InterfaceLanguage.stored
    var interfaceLanguageNeedsRestart: Bool { interfaceLanguage != launchInterfaceLanguage }

    var hasCompletedOnboarding: Bool {
        didSet { AppDefaults.current.set(hasCompletedOnboarding, forKey: Self.onboardingKey) }
    }

    // MARK: Derived

    var isRecording: Bool {
        if case .recording = dictationState { return true }
        return false
    }

    var isBusy: Bool {
        switch dictationState {
        case .transcribing, .cleaning, .inserting: true
        default: false
        }
    }

    /// Status line for the menu bar: Готов / Готовлю модель… / Слушаю… / Распознаю…
    var statusText: String {
        switch dictationState {
        case .idle: asrReadiness.title
        case .recording: String(localized: "Слушаю…")
        case .transcribing: String(localized: "Распознаю…")
        case .cleaning: String(localized: "Привожу в порядок…")
        case .inserting: String(localized: "Вставляю…")
        case .error(let message): message
        case .cancelled: String(localized: "Запись отменена")
        }
    }

    /// Second line under the status: while recording, how to finish (release / press the key);
    /// otherwise the hotkey hint when ready, or what is going on. While processing the hint stays:
    /// a press starts the next recording right away.
    var statusDetail: String {
        if case .recording(let locked) = dictationState { return settings.finishHint(locked: locked) }
        if dictationState == .idle, let detail = asrReadiness.detail { return detail }
        return hotkeyHint
    }

    /// Whether a hotkey press would start recording right now (models side only).
    var canDictate: Bool { asrReadiness.isReady }

    var hotkeyHint: String { settings.hotkeyHint }
    var lastDictation: HistoryRow? { history.first }

    /// The speech model (Fenny ships exactly one).
    var speechModel: ModelRow? { models.first }
    var hasInstalledASRModel: Bool { models.contains { $0.status.isInstalled } }
    var isDownloadingAnyModel: Bool { models.contains { $0.status.isDownloading } }

    var appVersion: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        return "\(short) (\(build))"
    }

    // MARK: Init

    @ObservationIgnored private var backend: FennyBackend?

    init(backend: FennyBackend) {
        settings = Self.loadSettings()
        hasCompletedOnboarding = AppDefaults.current.bool(forKey: Self.onboardingKey)
        Self.applyTheme(settings.theme)
        self.backend = backend
        backend.attach(to: self)
        refreshFnKeyState()
        // "Press Globe key to" has no change notification: re-read it whenever Fenny or one of
        // its windows comes forward (the user is back from System Settings).
        for name in [NSApplication.didBecomeActiveNotification, NSWindow.didBecomeKeyNotification] {
            fnObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshFnKeyState() }
            })
        }
    }
    @ObservationIgnored private var fnObservers: [NSObjectProtocol] = []

    /// The fn/Globe hint is worth showing: fn is the dictation key and macOS still uses it for something.
    var fnKeyNeedsFreeing: Bool { settings.hotkey == .fn && fnKeyIsFree == false }

    // MARK: Intents — models

    func downloadModel(id: String) { backend?.downloadModel(id: id) }
    func cancelDownload(id: String) { backend?.cancelDownload(id: id) }
    func deleteModel(id: String) { backend?.deleteModel(id: id) }
    /// After a failed load: try loading the installed model again.
    func retryModelPreparation() { backend?.retryModelPreparation() }

    /// Downloads the recommended speech model (onboarding, menu call to action).
    func downloadRecommendedModels() {
        for row in models where row.recommended && row.status == .notInstalled {
            downloadModel(id: row.id)
        }
    }

    // MARK: Intents — permissions

    func refreshPermissions() { backend?.refreshPermissions() }
    func requestPermission(_ kind: PermissionKind) { backend?.requestPermission(kind) }
    func openPermissionSettings(_ kind: PermissionKind) { backend?.openPermissionSettings(kind) }

    /// First permission still missing, in the order onboarding asks for them.
    var nextMissingPermission: PermissionKind? {
        PermissionKind.userFacing.first { permissions[$0] != .granted }
    }

    /// Starts (or resumes) the guided flow: asks for the next missing permission right away.
    func startGuidedPermissions() {
        guidedPermissionFlow = true
        askForNextPermission()
    }

    func stopGuidedPermissions() { guidedPermissionFlow = false }

    /// Asks the way that needs the fewest clicks: the system prompt for the microphone, otherwise
    /// registering Fenny in the list and opening exactly that Privacy pane.
    private func askForNextPermission() {
        guard let kind = nextMissingPermission else {
            guidedPermissionFlow = false
            bringOnboardingToFront?()
            return
        }
        // Only the system prompt: its "Open System Settings" button opens exactly the right pane
        // and closes itself. Opening the pane as well left the prompt hanging after the grant.
        if permissions[kind] == .denied && kind == .microphone {
            openPermissionSettings(kind)
        } else {
            requestPermission(kind)
        }
    }

    private func continueGuidedPermissions(after old: PermissionsState) {
        guard guidedPermissionFlow else { return }
        let newlyGranted = PermissionKind.userFacing.contains { old[$0] != .granted && permissions[$0] == .granted }
        guard newlyGranted else { return }
        // Short pause so the user sees the switch flip register before the next pane opens.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard let self, self.guidedPermissionFlow else { return }
            self.askForNextPermission()
        }
    }

    /// Reads "Press Globe key to" (AppleFnUsageType: 0 = Do Nothing, 1 = Change Input Source,
    /// 2 = Show Emoji & Symbols, 3 = Start Dictation) from the system preferences.
    func refreshFnKeyState() {
        let domain = "com.apple.HIToolbox" as CFString
        CFPreferencesAppSynchronize(domain)
        let value = CFPreferencesCopyAppValue("AppleFnUsageType" as CFString, domain) as? Int
        // Missing key means the factory default (Show Emoji & Symbols / Change Input Source), never "Do Nothing".
        let free = (value ?? 1) == 0
        if fnKeyIsFree != free { fnKeyIsFree = free }
    }

    /// System Settings › Keyboard, where "Press Globe key to" lives.
    func openKeyboardSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Intents — history

    func clearHistory() {
        history.removeAll()
        backend?.clearHistory()
    }

    func deleteHistoryItem(id: UUID) {
        history.removeAll { $0.id == id }
        backend?.deleteHistoryItem(id: id)
    }

    /// Settings › Privacy: dictation history plus Fenny's caches and unfinished downloads.
    /// Vocabulary, settings and downloaded models stay.
    func deleteHistoryAndCaches() {
        history.removeAll()
        backend?.deleteHistoryAndCaches()
    }

    /// Settings › About › «Удалить Fenny…»: removes the app and all its data, then quits.
    /// A no-op in QA runs (snapshots, the mock, CLI transcription).
    func uninstallFenny() {
        guard let backend else { return }
        Uninstaller.run(backend: backend, isQARun: AppContainer.shared.isQARun)
    }

    func copyHistoryItem(_ row: HistoryRow) {
        copyToClipboard(row.text)
    }

    func copyToClipboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    // MARK: Intents — vocabulary

    func addVocabulary(canonical: String, spokenForms: [String]) {
        let canonical = canonical.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !canonical.isEmpty else { return }
        vocabulary.append(VocabularyRow(canonical: canonical, spokenForms: Self.normalize(spokenForms)))
    }

    func updateVocabulary(_ row: VocabularyRow) {
        guard let i = vocabulary.firstIndex(where: { $0.id == row.id }) else { return }
        var row = row
        row.canonical = row.canonical.trimmingCharacters(in: .whitespacesAndNewlines)
        row.spokenForms = Self.normalize(row.spokenForms)
        vocabulary[i] = row
    }

    func deleteVocabulary(id: UUID) {
        vocabulary.removeAll { $0.id == id }
    }

    private static func normalize(_ forms: [String]) -> [String] {
        var seen = Set<String>()
        return forms
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    // MARK: Intents — app

    func completeOnboarding() {
        hasCompletedOnboarding = true
        // The login item waits for the end of onboarding; apply it now.
        backend?.settingsDidChange(settings)
    }

    func setInterfaceLanguage(_ language: InterfaceLanguage) {
        guard language != interfaceLanguage else { return }
        interfaceLanguage = language
        InterfaceLanguage.store(language)
    }

    /// HUD stop button in hands-free mode.
    func stopDictation() { backend?.stopDictation() }

    /// HUD × in hands-free mode: same as Esc.
    func cancelDictation() { backend?.cancelDictation() }

    /// HUD «Вернуть» after Esc.
    func recoverCancelledDictation() { backend?.recoverCancelledDictation() }

    /// Mouse entered / left the HUD pill: the undo offer must not run out while the user is reaching for it.
    func setUndoOfferPaused(_ paused: Bool) { backend?.setUndoOfferPaused(paused) }

    /// The HUD notice's button.
    func performHUDNoticeAction() {
        guard let action = hudNoticeAction else { return }
        backend?.performHUDNoticeAction(action)
    }

    /// Menu «Вставить последнюю» (Settings: «Вставить последнюю диктовку», ⌃⌥V).
    func pasteLastDictation() { backend?.pasteLastDictation(fromMenu: true) }

    /// «Сбросить статистику» (Settings › Statistics). Local counters only.
    func resetInsights() { InsightsService.shared.reset() }

    func quit() { NSApp.terminate(nil) }

    func reportProblem(from origin: ProblemReportOrigin) { openProblemReport?(origin) }

    /// Onboarding asked «Помогать улучшать Fenny?» and the user picked an answer.
    var usageStatisticsChoiceMade: Bool {
        get { AppDefaults.current.bool(forKey: Self.usageChoiceKey) }
        set { AppDefaults.current.set(newValue, forKey: Self.usageChoiceKey) }
    }

    func chooseUsageStatistics(_ enabled: Bool) {
        usageStatisticsChoiceMade = true
        settings.shareUsageStatistics = enabled
    }

    /// Starts a fresh instance and quits this one (needed once after granting Input Monitoring).
    /// With `resumingOnboardingAt`, the new instance reopens onboarding on that step.
    func relaunch(resumingOnboardingAt step: Int? = nil) {
        if let step { AppDefaults.current.set(step, forKey: Self.onboardingResumeKey) }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, _ in
            Task { @MainActor in NSApp.terminate(nil) }
        }
    }

    /// nil appearance = follow macOS. Dynamic theme colors re-resolve on their own.
    static func applyTheme(_ theme: AppTheme) {
        NSApplication.shared.appearance = switch theme {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    // MARK: Persistence

    private static let settingsKey = "FennySettings"
    private static let onboardingKey = "FennyHasCompletedOnboarding"
    private static let onboardingResumeKey = "FennyOnboardingResumeStep"
    private static let usageChoiceKey = "FennyUsageStatisticsChoiceMade"
    /// v1 shipped with Russian as the default; switch saved settings to Auto once.
    private static let autoLanguageMigrationKey = "FennyMigratedLanguageToAuto"
    /// Launch at login became the default; switch saved settings on once.
    private static let launchAtLoginMigrationKey = "FennyMigratedLaunchAtLoginOn"

    /// Step to reopen onboarding on after a relaunch; read once.
    func takeOnboardingResumeStep() -> Int? {
        let defaults = AppDefaults.current
        guard defaults.object(forKey: Self.onboardingResumeKey) != nil else { return nil }
        let step = defaults.integer(forKey: Self.onboardingResumeKey)
        defaults.removeObject(forKey: Self.onboardingResumeKey)
        return step
    }

    private static func loadSettings() -> AppSettings {
        guard let data = AppDefaults.current.data(forKey: settingsKey),
              var settings = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            // Fresh install: defaults are already current; later choices must not be "migrated".
            AppDefaults.current.set(true, forKey: launchAtLoginMigrationKey)
            AppDefaults.current.set(true, forKey: autoLanguageMigrationKey)
            return AppSettings()
        }
        if !AppDefaults.current.bool(forKey: launchAtLoginMigrationKey) {
            AppDefaults.current.set(true, forKey: launchAtLoginMigrationKey)
            if !settings.launchAtLogin {
                settings.launchAtLogin = true
                persist(settings)
            }
        }
        if !AppDefaults.current.bool(forKey: autoLanguageMigrationKey) {
            AppDefaults.current.set(true, forKey: autoLanguageMigrationKey)
            if settings.languages == [.ru] {
                // v1's Russian default was really «Russian or English»: keep both.
                settings.languages = DictationLanguages.migrate(.auto)
                persist(settings)
            }
        }
        // «Мои языки» migrated from the old single choice: save it once, so the Mac's languages are read
        // only now and not again on every launch.
        if !AppSettings.hasLanguages(data) { persist(settings) }
        return settings
    }

    private static func persist(_ settings: AppSettings) {
        if let data = try? JSONEncoder().encode(settings) {
            AppDefaults.current.set(data, forKey: settingsKey)
        }
    }
}
