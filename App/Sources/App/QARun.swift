import Foundation
import FennyCore

/// The app's preferences: the standard ones, or a throwaway suite in a QA run (`QARun`).
enum AppDefaults {
    nonisolated(unsafe) static let current: UserDefaults = QARun.isActive ? QARun.defaults : .standard
}

/// QA / debug runs (QA builds only, `FENNY_QA`): UI snapshots, the mock backend, CLI transcription, unattended
/// timed launches. They never send statistics, never start Sparkle and never write the real preferences: they read
/// the real values (registered as defaults of a throwaway suite) and write into that suite, removed when the run quits.
enum QARun {
    /// The mock backend instead of the real modules (snapshots, the HUD demo).
    static let usesMock = LaunchArguments.bool("FennyDemoHUD") || LaunchArguments.string("FennySnapshotDir") != nil
        || LaunchArguments.string("FennyHUDScenario") != nil || LaunchArguments.bool("FennyUseMock") || smokeTestSeconds > 0
    /// `-FennySmokeTest <seconds>` (every build): the mock backend, then quit.
    /// 0 when absent or outside 1…60 s (`LaunchSwitches.smokeTestSeconds`).
    static let smokeTestSeconds = LaunchSwitches.smokeTestSeconds(
        in: ProcessInfo.processInfo.arguments, qaBuild: LaunchArguments.isQABuild) ?? 0
    /// In the build users get only the smoke test makes this true: every other `-Fenny…` QA switch reads as absent
    /// there (`LaunchArguments`).
    static let isActive = usesMock || transcribesFile || LaunchArguments.double("FennyQuitAfterSeconds") > 0

    #if FENNY_QA
    private static var transcribesFile: Bool { LaunchArguments.string(TranscribeFileDebug.pathKey) != nil }
    #else
    private static var transcribesFile: Bool { false }
    #endif

    static let suiteName = "\(Product.bundleIdentifier).qa-\(ProcessInfo.processInfo.processIdentifier)"

    nonisolated(unsafe) static let defaults: UserDefaults = {
        let suite = UserDefaults(suiteName: suiteName) ?? .standard
        suite.register(defaults: UserDefaults.standard.persistentDomain(forName: Product.bundleIdentifier) ?? [:])
        return suite
    }()

    /// At quit: the throwaway suite (and its plist) goes.
    static func removeDefaults() {
        guard isActive else { return }
        defaults.removePersistentDomain(forName: suiteName)
        let plist = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?
            .appending(path: "Preferences/\(suiteName).plist")
        if let plist { try? FileManager.default.removeItem(at: plist) }
    }
}
