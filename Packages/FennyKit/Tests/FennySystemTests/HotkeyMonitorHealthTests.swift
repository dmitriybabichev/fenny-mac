import CoreFoundation
import Foundation
import Testing
@testable import FennySystem

// HotkeyMonitor with a fake tap and a fake system (no real event tap, no permissions needed).

private final class FakeTap: EventTapping {
    var isValid = true
    var isEnabled = true
    var enableCalls = 0
    func enable() { enableCalls += 1; isEnabled = true }
}

@MainActor private final class FakeSystem {
    var now: TimeInterval = 100
    var modifiers: KeyModifiers = []
    var secureInput = false
    /// Ordinary keys physically down (key codes).
    var keysDown: Set<UInt16> = []
    var keyQueries = 0
    var keyEvents: UInt32 = 0
    var taps: [FakeTap] = []
    var failTapCreation = false

    func environment() -> HotkeyMonitor.Environment {
        HotkeyMonitor.Environment(
            makeTap: { [unowned self] _ in
                if self.failTapCreation { return nil }
                let tap = FakeTap()
                self.taps.append(tap)
                return tap
            },
            systemModifiers: { [unowned self] in self.modifiers },
            keyIsDown: { [unowned self] code in
                self.keyQueries += 1
                return code == KeyCode.fn ? self.modifiers.contains(.fn) : self.keysDown.contains(code)
            },
            secureInput: { [unowned self] in self.secureInput },
            systemKeyEvents: { [unowned self] in self.keyEvents },
            schedulesRechecks: false,
            log: { _ in }
        )
    }
}

private final class Clock: @unchecked Sendable { var now: TimeInterval = 100 }

@MainActor
private func makeMonitor(_ system: FakeSystem, trigger: HotkeyTrigger = .fn) -> (HotkeyMonitor, Clock) {
    let clock = Clock()
    let monitor = HotkeyMonitor(configuration: .init(trigger: trigger), clock: { clock.now },
                                environment: system.environment())
    return (monitor, clock)
}

private func fnDown(_ extra: KeyModifiers = []) -> KeyInput {
    KeyInput(.flagsChanged, keyCode: KeyCode.fn, modifiers: KeyModifiers.fn.union(extra))
}
private func fnUp(_ remaining: KeyModifiers = []) -> KeyInput { KeyInput(.flagsChanged, keyCode: KeyCode.fn, modifiers: remaining) }

@MainActor
@Suite struct HotkeyMonitorHealthTests {
    /// Defect: the health check's «tap was off, re-enabled» path did not reconcile the decider with the
    /// physical key, unlike the tap-disabled callback and the rebuild: a hold whose release was lost
    /// while the tap was off stayed «recording» until the next press.
    @Test func reenableFromTheHealthCheckEndsALostHold() throws {
        let system = FakeSystem()
        let (monitor, clock) = makeMonitor(system)
        var actions: [HotkeyAction] = []
        monitor.onAction = { actions.append($0) }
        try monitor.start()
        system.modifiers = .fn
        monitor.inject(fnDown())
        #expect(actions == [.pressBegan])
        // The tap goes off silently; fn is released meanwhile.
        system.taps[0].isEnabled = false
        system.modifiers = []
        clock.now += 5
        #expect(monitor.checkHealth() == .reenabled)
        #expect(actions == [.pressBegan, .pressEnded])
        #expect(monitor.decider.state == .idle)
        #expect(monitor.snapshot().reenabledCount == 1)
    }

    @Test func deafTapWithTheKeyHeldIsRebuiltOncePerPress() throws {
        let system = FakeSystem()
        let (monitor, clock) = makeMonitor(system)
        var missed: [HotkeyMonitor.MissedPress] = []
        var actions: [HotkeyAction] = []
        monitor.onPressMissed = { missed.append($0) }
        monitor.onAction = { actions.append($0) }
        try monitor.start()
        _ = monitor.checkHealth()
        // fn goes down; the tap delivers nothing.
        system.modifiers = .fn
        clock.now += 1.5
        #expect(monitor.checkHealth() == .ok)
        clock.now += TriggerWatch.grace
        monitor.recheckWatch()
        #expect(system.taps.count == 2, "rebuilt")
        #expect(missed == [.tapRebuilt])
        // No dictation is started for the half-seen press.
        #expect(actions.isEmpty)
        // The rebuild is reported to the backend's log on the next tick.
        clock.now += 1.5
        if case .rebuilt = monitor.checkHealth() {} else { Issue.record("rebuild not reported") }
        clock.now += 1.5
        #expect(monitor.checkHealth() == .ok)
        #expect(missed == [.tapRebuilt])
        let snap = monitor.snapshot()
        #expect(snap.rebuiltCount == 1)
        #expect(snap.missedPressCount == 1)
        #expect(snap.lastMiss?.finding == .notDelivered(tapDeliveredOther: false))
    }

    @Test func secureInputTellsTheUserInsteadOfRebuilding() throws {
        let system = FakeSystem()
        let (monitor, clock) = makeMonitor(system)
        var missed: [HotkeyMonitor.MissedPress] = []
        monitor.onPressMissed = { missed.append($0) }
        try monitor.start()
        system.secureInput = true
        system.modifiers = .fn
        clock.now += 1.5
        _ = monitor.checkHealth()
        clock.now += TriggerWatch.grace
        monitor.recheckWatch()
        #expect(missed == [.secureInput])
        #expect(system.taps.count == 1)
        #expect(monitor.snapshot().secureInputNow)
    }

    /// Arrow keys (and Home/End, Page Up/Down, forward delete, F-keys) carry the fn flag while held. A
    /// long arrow hold in a password field must not say «dictation paused», and must not count a miss.
    @Test(arguments: [false, true]) func fnFlagFromAnArrowKeyIsNotAPress(secure: Bool) throws {
        let system = FakeSystem()
        let (monitor, clock) = makeMonitor(system)
        var missed: [HotkeyMonitor.MissedPress] = []
        monitor.onPressMissed = { missed.append($0) }
        try monitor.start()
        system.secureInput = secure
        system.modifiers = .fn
        system.keysDown = [123]  // left arrow
        for _ in 0..<6 {
            clock.now += 1.5
            #expect(monitor.checkHealth() == .ok)
            clock.now += TriggerWatch.grace
            monitor.recheckWatch()
        }
        #expect(missed.isEmpty)
        #expect(system.taps.count == 1, "no rebuild")
        #expect(monitor.snapshot().missedPressCount == 0)
        #expect(monitor.liveStatus() == .notPressed)
    }

    /// The key scan runs only while the trigger reads down: an idle tick asks the system about no key.
    @Test func noKeyScanWhileTheTriggerIsUp() throws {
        let system = FakeSystem()
        let (monitor, clock) = makeMonitor(system)
        try monitor.start()
        system.keyQueries = 0
        clock.now += 1.5
        _ = monitor.checkHealth()
        #expect(system.keyQueries == 0)
    }

    @Test func noWatchdogWhileADictationRuns() throws {
        let system = FakeSystem()
        let (monitor, clock) = makeMonitor(system)
        var missed: [HotkeyMonitor.MissedPress] = []
        monitor.onPressMissed = { missed.append($0) }
        monitor.isDictationActive = { true }
        try monitor.start()
        system.modifiers = .fn
        _ = monitor.checkHealth()
        clock.now += 1
        monitor.recheckWatch()
        _ = monitor.checkHealth()
        #expect(missed.isEmpty)
        #expect(system.taps.count == 1)
    }

    /// The clean-press rule stays (Cmd+fn is a shortcut) …
    @Test func realCommandHeldWithFnIsStillAChord() throws {
        let system = FakeSystem()
        let (monitor, clock) = makeMonitor(system)
        var actions: [HotkeyAction] = []
        monitor.onAction = { actions.append($0) }
        try monitor.start()
        system.modifiers = .command
        monitor.inject(KeyInput(.flagsChanged, keyCode: KeyCode.leftCommand, modifiers: .command))
        _ = monitor.checkHealth()
        clock.now += 3
        _ = monitor.checkHealth()
        system.modifiers = [.command, .fn]
        monitor.inject(fnDown(.command))
        #expect(actions.isEmpty)
    }

    /// … but a modifier the system has reported as held for a long time, with no key going down or up
    /// for it, is a phantom (another input device, a stuck key): fn alone starts a dictation.
    @Test func phantomShiftDoesNotBlockTheTrigger() throws {
        let system = FakeSystem()
        let (monitor, clock) = makeMonitor(system)
        var actions: [HotkeyAction] = []
        monitor.onAction = { actions.append($0) }
        try monitor.start()
        system.modifiers = .shift
        var t = 0.0
        while t <= PhantomModifiers.minimumHold {
            _ = monitor.checkHealth()
            clock.now += 1.5
            t += 1.5
        }
        system.modifiers = [.shift, .fn]
        monitor.inject(fnDown(.shift))
        #expect(actions == [.pressBegan])
        clock.now += 2
        monitor.inject(fnUp(.shift))
        #expect(actions == [.pressBegan, .pressEnded])
        #expect(monitor.snapshot().phantomAcceptedCount == 1)
    }

    @Test func snapshotCountsWhatTheTapDelivered() throws {
        let system = FakeSystem()
        let (monitor, clock) = makeMonitor(system)
        try monitor.start()
        _ = monitor.checkHealth()
        monitor.inject(fnDown())
        clock.now += 2
        monitor.inject(fnUp())
        clock.now += 10
        _ = monitor.checkHealth()
        let snap = monitor.snapshot()
        #expect(snap.tapExists)
        #expect(snap.tapEnabled)
        #expect(snap.triggerDownCount == 1)
        #expect(snap.pressBeganCount == 1)
        #expect(snap.healthTicks == 2)
        #expect(snap.secondsSinceTriggerEvent == 10)
        #expect(snap.secondsSinceAnyEvent == 10)
        #expect(snap.decider == "idle")
    }

    @Test func liveStatusSeparatesSystemTapAndDecider() throws {
        let system = FakeSystem()
        let (monitor, _) = makeMonitor(system)
        try monitor.start()
        #expect(monitor.liveStatus() == .notPressed)
        system.modifiers = .fn
        #expect(monitor.liveStatus() == .notDelivered)
        monitor.inject(fnDown())
        #expect(monitor.liveStatus() == .accepted)
        monitor.inject(fnUp())
        system.modifiers = []
        #expect(monitor.liveStatus() == .notPressed)
    }

    @Test func notRunningHasNoLiveStatus() {
        let system = FakeSystem()
        let (monitor, _) = makeMonitor(system)
        #expect(monitor.liveStatus() == nil)
        #expect(monitor.snapshot().tapExists == false)
    }
}

@Suite struct EventTapHandleTests {
    /// Defect: the handle removed the run loop source but never invalidated the mach port, so every
    /// rebuild left the old (disabled) tap registered with the window server.
    @Test func releasingTheHandleInvalidatesThePort() {
        var context = CFMachPortContext()
        guard let port = CFMachPortCreate(kCFAllocatorDefault, { _, _, _, _ in }, &context, nil) else {
            Issue.record("no port"); return
        }
        var enabled: [Bool] = []
        do {
            let handle = EventTapHandle(port: port, setEnabled: { _, on in enabled.append(on) }, readEnabled: { _ in true })
            #expect(handle.isValid)
        }
        #expect(!CFMachPortIsValid(port))
        #expect(enabled == [true, false])
    }
}
