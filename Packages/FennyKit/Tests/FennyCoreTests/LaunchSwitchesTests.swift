import Foundation
import Testing
@testable import FennyCore

@Suite struct LaunchSwitchesTests {
    let args = ["/Applications/Fenny.app/Contents/MacOS/Fenny",
                "-FennySnapshotDir", "/tmp/snaps",
                "-FennyUseMock", "YES",
                "-FennyUpdateFeedURL", "http://localhost:8000/appcast.xml"]

    @Test func qaBuildHonoursEverySwitch() {
        #expect(LaunchSwitches.value("FennySnapshotDir", in: args, qaBuild: true) == "/tmp/snaps")
        #expect(LaunchSwitches.value("FennyUseMock", in: args, qaBuild: true) == "YES")
        #expect(LaunchSwitches.value("FennyUpdateFeedURL", in: args, qaBuild: true) == "http://localhost:8000/appcast.xml")
    }

    @Test func shippedBuildIgnoresQASwitches() {
        #expect(LaunchSwitches.value("FennySnapshotDir", in: args, qaBuild: false) == nil)
        #expect(LaunchSwitches.value("FennyUseMock", in: args, qaBuild: false) == nil)
        for key in ["FennyTranscribeFile", "FennyModelsRoot", "FennyQuitAfterSeconds",
                    "FennyHUDScenario", "FennyDemoHUD", "FennyMockReadiness", "FennyIdleUnloadSeconds"] {
            #expect(LaunchSwitches.value(key, in: ["Fenny", "-" + key, "x"], qaBuild: false) == nil)
        }
    }

    @Test func shippedBuildKeepsOnlyTheSignedFeedOverrideAndTheSmokeTest() {
        #expect(LaunchSwitches.shippedKeys == ["FennyUpdateFeedURL", "FennySmokeTest"])
        #expect(LaunchSwitches.value("FennyUpdateFeedURL", in: args, qaBuild: false) == "http://localhost:8000/appcast.xml")
    }

    @Test func shippedBuildHonoursTheReleaseSmokeTest() {
        // The very build users get is launched before a release; it must be possible to ask it for a
        // mock-backend run that quits by itself.
        #expect(LaunchSwitches.value("FennySmokeTest", in: ["Fenny", "-FennySmokeTest", "6"], qaBuild: false) == "6")
    }

    @Test func lastOccurrenceWinsAndEmptyOrMissingValueIsNil() {
        #expect(LaunchSwitches.value("FennyUseMock", in: ["F", "-FennyUseMock", "NO", "-FennyUseMock", "YES"], qaBuild: true) == "YES")
        #expect(LaunchSwitches.value("FennyUseMock", in: ["F", "-FennyUseMock", ""], qaBuild: true) == nil)
        #expect(LaunchSwitches.value("FennyUseMock", in: ["F", "-FennyUseMock"], qaBuild: true) == nil)
        #expect(LaunchSwitches.value("FennyUseMock", in: ["F", "FennyUseMock", "YES"], qaBuild: true) == nil)
    }

    /// The shipped app must not crash or hang on a hostile value: only 1…60 s is a smoke test, anything else
    /// reads as absent (no mock backend, no timed quit).
    struct SmokeRow: Sendable, CustomTestStringConvertible {
        let value: String?
        let expected: Double?
        var testDescription: String { value ?? "(absent)" }
    }

    static let smokeRows: [SmokeRow] = [
        SmokeRow(value: "6", expected: 6),
        SmokeRow(value: "1", expected: 1),
        SmokeRow(value: "60", expected: 60),
        SmokeRow(value: "2.5", expected: 2.5),
        SmokeRow(value: nil, expected: nil),
        SmokeRow(value: "0", expected: nil),
        SmokeRow(value: "0.5", expected: nil),
        SmokeRow(value: "60.01", expected: nil),
        SmokeRow(value: "-6", expected: nil),
        SmokeRow(value: "inf", expected: nil),
        SmokeRow(value: "-inf", expected: nil),
        SmokeRow(value: "infinity", expected: nil),
        SmokeRow(value: "nan", expected: nil),
        SmokeRow(value: "1e308", expected: nil),
        SmokeRow(value: "1e400", expected: nil),
        SmokeRow(value: "9223372036854775807", expected: nil),
        SmokeRow(value: "six", expected: nil),
        SmokeRow(value: "0x10", expected: 16),  // Swift reads hex floats; in range, harmless
    ]

    @Test(arguments: smokeRows) func smokeTestSecondsAreClamped(_ row: SmokeRow) {
        let arguments = ["Fenny"] + (row.value.map { ["-FennySmokeTest", $0] } ?? [])
        for qa in [false, true] {
            #expect(LaunchSwitches.smokeTestSeconds(in: arguments, qaBuild: qa) == row.expected)
        }
    }
}
