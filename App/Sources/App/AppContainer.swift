import AppKit
import Foundation
import FennyCore
import FennyWhisperMLX

/// Process-wide wiring: one view model, one backend, the windows. Both the SwiftUI `App`
/// and the `AppDelegate` reach the same instances through `AppContainer.shared`.
@MainActor
final class AppContainer {
    static let shared = AppContainer()

    let model: AppViewModel
    let backend: FennyBackend
    /// Non-nil while the UI runs on the mock backend.
    let mock: MockBackend?
    let windows: WindowsController
    let updater: AppUpdater
    /// Clean-exit marker and the «Fenny неожиданно закрылся» prompt (real runs only, never QA runs).
    let crashMonitor: CrashMonitor
    let isQARun: Bool
    /// QA runs only: their scratch folder (telemetry, insights), removed on quit.
    let qaScratch: URL?

    private init() {
        crashMonitor = CrashMonitor()
        // Mock only for UI snapshots / demo; the real app runs the real modules.
        let useMock = QARun.usesMock
        // QA / debug runs never send statistics or touch the real queue: they get a scratch folder.
        let isQARun = QARun.isActive
        // First thing in the process that touches localized strings: pick the UI language now.
        InterfaceLanguage.applyFallbackIfNeeded()
        self.isQARun = isQARun
        // QA runs keep their scratch data in one folder per run, removed when the run quits.
        let qaScratch = isQARun
            ? FileManager.default.temporaryDirectory.appending(path: "FennyQA-\(ProcessInfo.processInfo.processIdentifier)", directoryHint: .isDirectory)
            : nil
        self.qaScratch = qaScratch
        TelemetryService.shared = TelemetryService(
            directory: qaScratch?.appending(path: "telemetry") ?? TelemetryStore.defaultDirectory,
            networkAllowed: !isQARun)
        // «Статистика» is local-only; QA runs get their own scratch folder, the mock shows sample data.
        InsightsService.shared = InsightsService(
            directory: qaScratch?.appending(path: "insights") ?? InsightsStore.defaultDirectory)
        if useMock { InsightsService.shared.replaceAll(InsightsService.sampleDays()) }
        let mock: MockBackend? = useMock ? MockBackend() : nil
        let backend: FennyBackend = mock ?? RealBackend()
        self.mock = mock
        self.backend = backend
        self.model = AppViewModel(backend: backend)
        // QA / debug runs never start Sparkle: no update checks from snapshots, CLI transcription,
        // the mock backend or unattended timed launches.
        self.updater = AppUpdater(enabled: !isQARun)
        self.windows = WindowsController(model: model, updater: updater)
        let model = self.model
        TelemetryService.shared.contextProvider = {
            TelemetryContext(appVersion: SystemInfo.appVersion, appBuild: SystemInfo.appBuild,
                             macOSMajor: SystemInfo.macOSMajor, chipFamily: SystemInfo.chipFamily,
                             interfaceLanguage: SystemInfo.interfaceLanguage,
                             modelID: model.speechModel?.id ?? "none")
        }
        TelemetryService.shared.setEnabled(model.settings.shareUsageStatistics)
    }
}

/// Hidden launch arguments for screenshots and manual QA, e.g. `-FennyDemoHUD YES`.
/// Command line only (see `LaunchArguments`), never the persistent defaults domain.
struct LaunchOptions {
    var demoHUD: Bool
    var showSettings: Bool
    var showOnboarding: Bool
    /// "light" | "dark" to force an appearance regardless of the system.
    var appearance: String?

    static var current: LaunchOptions {
        LaunchOptions(
            demoHUD: LaunchArguments.bool("FennyDemoHUD"),
            showSettings: LaunchArguments.bool("FennyShowSettings"),
            showOnboarding: LaunchArguments.bool("FennyShowOnboarding"),
            appearance: LaunchArguments.string("FennyAppearance")
        )
    }
}
