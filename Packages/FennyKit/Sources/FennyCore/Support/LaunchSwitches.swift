import Foundation

/// The pure part of the app's hidden `-Fenny…` launch switches (the app's `LaunchArguments` passes the command line
/// and whether this is a QA build).
///
/// A QA build (compilation condition `FENNY_QA`: every Debug build, and Release only via `./build.sh Release --qa`)
/// honours every switch. The build users get (`./build.sh Release`, no `FENNY_QA`) honours only
/// `shippedKeys`: everything else reads as absent, so no QA run, snapshot or test hook can be started on a user's
/// Mac (only the release smoke test's mock-backend launch). The switches that would be harmful there (`-FennyTranscribeFile`,
/// `-FennyModelsRoot`, …) are also compiled out of it (`#if FENNY_QA`,
/// `scripts/check-debug-flags.sh`).
public enum LaunchSwitches {
    /// Honoured by every build. `-FennyUpdateFeedURL`: Sparkle still requires the feed and the update to be signed
    /// with our EdDSA key (`SURequireSignedFeed`, `SUVerifyUpdateBeforeExtraction`), so another feed can't install
    /// foreign code; it is how an installed release is update-tested against a local appcast.
    /// `-FennySmokeTest <seconds>`: the release smoke test launches the very build
    /// users get; this starts it on the mock backend (no dictation, no hotkey tap, no Sparkle, no network) and quits
    /// it after that many seconds. It always means the mock backend, so it can't be used to run the real one unattended.
    public static let shippedKeys: Set<String> = ["FennyUpdateFeedURL", "FennySmokeTest"]

    /// The value after `-<key>` (last occurrence wins); nil when absent, empty, or not honoured by this build.
    public static func value(_ key: String, in arguments: [String], qaBuild: Bool) -> String? {
        guard qaBuild || shippedKeys.contains(key) else { return nil }
        guard let index = arguments.lastIndex(of: "-" + key), index + 1 < arguments.count else { return nil }
        let value = arguments[index + 1]
        return value.isEmpty ? nil : value
    }

    /// The only smoke-test lengths honoured: a value outside it (0, negative, `inf`, `nan`, `1e308`, not a number)
    /// would crash `Duration.seconds` or never quit, so it reads as absent.
    public static let smokeTestRange: ClosedRange<Double> = 1...60

    /// `-FennySmokeTest <seconds>` when present and within `smokeTestRange`; nil otherwise.
    public static func smokeTestSeconds(in arguments: [String], qaBuild: Bool) -> Double? {
        guard let text = value("FennySmokeTest", in: arguments, qaBuild: qaBuild),
              let seconds = Double(text), seconds.isFinite, smokeTestRange.contains(seconds) else { return nil }
        return seconds
    }
}
