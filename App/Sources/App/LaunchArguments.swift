import Foundation
import FennyCore

/// Hidden QA/debug switches (`-FennyTranscribeFile …`, `-FennyModelsRoot …`, `-FennySnapshotDir …`,
/// `-FennyUseMock YES`, …), read from the actual command line only.
///
/// QA builds only (`FENNY_QA`: every Debug build, Release via `./build.sh Release --qa`). The build users get honours
/// only `LaunchSwitches.shippedKeys` (`-FennyUpdateFeedURL`); every other switch reads as absent there, and the
/// harmful ones (`-FennyTranscribeFile`, `-FennyModelsRoot`, …) are not compiled in at all
/// (`scripts/check-debug-flags.sh`).
///
/// `UserDefaults.standard` would also answer from the persistent `app.fenny.mac` domain, so a stray
/// `defaults write app.fenny.mac FennySnapshotDir /tmp` would switch every later launch to the mock
/// backend (or quit it) — these switches must never stick.
enum LaunchArguments {
    #if FENNY_QA
    static let isQABuild = true
    /// Logged once at launch; `scripts/check-debug-flags.sh` refuses a binary that contains it.
    static let qaBuildMarker = "QA build: debug launch switches are honoured"
    #else
    static let isQABuild = false
    #endif

    static func string(_ key: String, arguments: [String] = ProcessInfo.processInfo.arguments) -> String? {
        LaunchSwitches.value(key, in: arguments, qaBuild: isQABuild)
    }

    static func bool(_ key: String) -> Bool {
        guard let value = string(key)?.lowercased() else { return false }
        return ["yes", "true", "1"].contains(value)
    }

    /// 0 when absent, not a number, or not finite (`inf`/`nan` would trap in `Duration.seconds`).
    static func double(_ key: String) -> Double {
        guard let value = string(key).flatMap(Double.init), value.isFinite else { return 0 }
        return value
    }
}
