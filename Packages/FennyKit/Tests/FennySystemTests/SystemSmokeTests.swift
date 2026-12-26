import CoreGraphics
import Foundation
import Testing
import FennyAudio
@testable import FennySystem

@Suite @MainActor struct PermissionsModelTests {
    @Test func reflectsProviderAndImpliesInputMonitoring() {
        var granted: Set<PermissionKind> = [.microphone, .accessibility]
        let model = PermissionsModel { kind in granted.contains(kind) ? .granted : .denied }
        #expect(model.microphone == .granted)
        #expect(model.accessibility == .granted)
        #expect(model.inputMonitoring == .denied)
        #expect(model.isReadyForDictation)
        #expect(model.missing.isEmpty, "Accessibility covers the listen tap")

        granted = [.microphone]
        model.refresh()
        #expect(!model.isReadyForDictation)
        #expect(model.missing == [.accessibility, .inputMonitoring])
    }

    @Test func settingsURLs() {
        for kind in PermissionKind.allCases {
            #expect(kind.settingsURL.scheme == "x-apple.systempreferences")
            #expect(!kind.title.isEmpty)
        }
        #expect(Permissions.keyboardSettingsURL.absoluteString.contains("Keyboard"))
    }

    @Test func realChecksDoNotCrash() {
        // Only verifies the calls are safe without permissions; values depend on the machine.
        _ = Permissions.status(of: .microphone)
        _ = Permissions.status(of: .accessibility)
        _ = Permissions.status(of: .inputMonitoring)
        _ = Permissions.canPostEvents()
    }
}

@Suite @MainActor struct HotkeyMonitorTests {
    @Test func injectRoutesThroughDecider() {
        final class Clock: @unchecked Sendable { var now: TimeInterval = 0 }
        let clock = Clock()
        let monitor = HotkeyMonitor(configuration: .init(trigger: .fn), clock: { clock.now })
        var actions: [HotkeyAction] = []
        monitor.onAction = { actions.append($0) }

        monitor.inject(KeyInput(.flagsChanged, keyCode: KeyCode.fn, modifiers: [.fn]))
        clock.now = 1
        monitor.inject(KeyInput(.flagsChanged, keyCode: KeyCode.fn, modifiers: []))
        #expect(actions == [.pressBegan, .pressEnded])
        #expect(!monitor.isRunning)

        monitor.configuration = .init(trigger: .rightOption)
        monitor.inject(KeyInput(.flagsChanged, keyCode: KeyCode.fn, modifiers: [.fn]))
        #expect(actions.count == 2, "Fn no longer triggers after switching to Right Option")
    }

    @Test func resetSessionDropsPressedSessionSilently() {
        final class Clock: @unchecked Sendable { var now: TimeInterval = 0 }
        let clock = Clock()
        let monitor = HotkeyMonitor(configuration: .init(trigger: .fn), clock: { clock.now })
        var actions: [HotkeyAction] = []
        monitor.onAction = { actions.append($0) }

        // The app refuses to start (no mic / model loading) and forgets the press.
        monitor.inject(KeyInput(.flagsChanged, keyCode: KeyCode.fn, modifiers: [.fn]))
        #expect(actions == [.pressBegan])
        monitor.resetSession()
        #expect(!monitor.decider.isRecording)

        // The physical release of that press must not become a stray pressEnded...
        clock.now = 0.1
        monitor.inject(KeyInput(.flagsChanged, keyCode: KeyCode.fn, modifiers: []))
        #expect(actions == [.pressBegan])
        #expect(monitor.decider.nextDeadline == nil, "no double-tap window is pending after a reset")

        // ...and the next press starts a fresh session instead of being swallowed as a "stop".
        clock.now = 2
        monitor.inject(KeyInput(.flagsChanged, keyCode: KeyCode.fn, modifiers: [.fn]))
        #expect(actions == [.pressBegan, .pressBegan])
    }

    @Test func resetSessionWhileLockedForgetsTheLock() {
        final class Clock: @unchecked Sendable { var now: TimeInterval = 0 }
        let clock = Clock()
        let monitor = HotkeyMonitor(configuration: .init(trigger: .fn), clock: { clock.now })
        var actions: [HotkeyAction] = []
        monitor.onAction = { actions.append($0) }
        let down = KeyInput(.flagsChanged, keyCode: KeyCode.fn, modifiers: [.fn])
        let up = KeyInput(.flagsChanged, keyCode: KeyCode.fn, modifiers: [])

        monitor.inject(down); clock.now = 0.1; monitor.inject(up)
        clock.now = 0.2; monitor.inject(down); clock.now = 0.3; monitor.inject(up)
        #expect(actions == [.pressBegan, .doubleTap])
        #expect(monitor.decider.state == .locked)

        // Recording hit its length cap: the controller stopped on its own.
        monitor.resetSession()
        clock.now = 5
        monitor.inject(down)
        #expect(actions == [.pressBegan, .doubleTap, .pressBegan], "a new press records again rather than acting as the stop-tap of a dead session")
    }

    @Test func modifiersFromCGEventFlags() {
        let flags: CGEventFlags = [.maskCommand, .maskSecondaryFn, .maskAlphaShift, .maskNumericPad]
        #expect(KeyModifiers(flags) == [.command, .fn], "caps lock and numpad bits are ignored")
        #expect(KeyModifiers([.maskShift, .maskControl, .maskAlternate]) == [.shift, .control, .option])
    }
}

@Suite struct SystemSmokeTests {
    @Test @MainActor func frontmostAppIsReadable() {
        // May be nil in a headless session; must not crash.
        if let app = FrontmostApp.current() {
            #expect(app.processID > 0)
            #expect(app.isStillFrontmost)
        }
    }

    @Test func inputDeviceListingIsConsistent() {
        let devices = AudioInputDevices.list()
        for d in devices {
            #expect(!d.name.isEmpty)
            #expect(!d.uid.isEmpty)
            #expect(AudioInputDevices.device(forUID: d.uid) == d)
        }
        #expect(devices.filter(\.isDefault).count <= 1)
        if let def = AudioInputDevices.defaultInputDeviceID(), !devices.isEmpty {
            #expect(devices.contains { $0.id == def })
        }
    }

    @Test func pasteKeyCodeIsAValidVirtualKey() {
        let code = KeyCodeResolver.pasteKeyCode()
        #expect(code < 128)
    }

    @Test @MainActor func soundCuesAreSilentWhenDisabled() {
        let cues = SoundCues(isEnabled: false)
        cues.play(.start) // no-op, must not crash
        cues.volume = 0.1
        #expect(cues.volume == 0.1)
    }

    @Test @MainActor func recorderPrepareWithoutStarting() {
        // Building the engine graph needs no mic permission and must not start capture.
        let recorder = AudioRecorder(configuration: .init(maxDuration: 5))
        #expect(!recorder.isRecording)
        #expect(recorder.duration == 0)
        recorder.cancel() // no-op when idle
        #expect(recorder.stop().samples.isEmpty)
        recorder.teardownEngine()
    }
}
