import CoreGraphics
import Foundation
import FennyCore

/// Thin CGEventTap shell around `HotkeyDecider`. Listen-only session tap: it never swallows events,
/// so Fn may still open the emoji picker unless the user sets "Press 🌐 key to: Do Nothing".
///
/// Permissions: a listen-only keyboard tap needs Input Monitoring (Accessibility also satisfies it).
/// `start()` throws `eventTapUnavailable` when neither is granted.
@MainActor
public final class HotkeyMonitor {
    public enum MonitorError: Error, LocalizedError, Sendable {
        case eventTapUnavailable
        public var errorDescription: String? {
            "Не удалось отслеживать клавиши: нужен доступ «Мониторинг ввода» или «Универсальный доступ»."
        }
    }

    /// A press the user made that did not reach the decider, and what was done about it (the app shows
    /// a short HUD notice). At most once per physical press.
    public enum MissedPress: Sendable, Equatable {
        /// Secure input is on (a password field, Terminal's Secure Keyboard Entry): dictation is paused.
        case secureInput
        /// The tap delivered nothing and was rebuilt; the user has to press again.
        case tapRebuilt
    }

    /// The system around the tap. `live` in the app; tests pass fakes (no real tap, no permissions).
    struct Environment {
        var makeTap: @MainActor (HotkeyMonitor) -> (any EventTapping)?
        /// Modifier flags the system reports as held now (`CGEventSource.flagsState`).
        var systemModifiers: @MainActor () -> KeyModifiers
        /// Physical state of one key (`CGEventSource.keyState`).
        var keyIsDown: @MainActor (UInt16) -> Bool
        var secureInput: @MainActor () -> Bool
        /// Key downs + modifier changes the system counted (for `TapLiveness`).
        var systemKeyEvents: @MainActor () -> UInt32
        /// Re-evaluate a suspicious press after `TriggerWatch.grace` with a one-shot timer (tests call
        /// `recheckWatch()` themselves).
        var schedulesRechecks: Bool = true
        var log: @Sendable (String) -> Void = { FennyLog.shared.info($0) }

        static var live: Environment {
            Environment(
                makeTap: { monitor in
                    let mask: CGEventMask =
                        (1 << CGEventType.keyDown.rawValue) |
                        (1 << CGEventType.keyUp.rawValue) |
                        (1 << CGEventType.flagsChanged.rawValue)
                    guard let tap = CGEvent.tapCreate(
                        tap: .cgSessionEventTap,
                        place: .headInsertEventTap,
                        options: .listenOnly,
                        eventsOfInterest: mask,
                        callback: hotkeyTapCallback,
                        userInfo: Unmanaged.passUnretained(monitor).toOpaque()
                    ) else { return nil }
                    return EventTapHandle(port: tap)
                },
                systemModifiers: { KeyModifiers(CGEventSource.flagsState(.combinedSessionState)) },
                keyIsDown: { CGEventSource.keyState(.combinedSessionState, key: CGKeyCode($0)) },
                secureInput: { SecureInput.isEnabled },
                systemKeyEvents: {
                    CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
                        &+ CGEventSource.counterForEventType(.combinedSessionState, eventType: .flagsChanged)
                }
            )
        }
    }

    public var onAction: ((HotkeyAction) -> Void)?
    /// Return/Enter went down (learn-from-corrections commits a fix on it). Carries nothing else: never
    /// which other keys were pressed, never characters. Shift+Return (a newline almost everywhere) and
    /// auto-repeat don't count. Keep it cheap: it runs inside the tap callback.
    public var onReturnKey: (@MainActor () -> Void)?
    /// Any other key went down (typing): learn-from-corrections only stamps the time, so a word read
    /// before the last keystroke is never taken as final. Carries nothing: no key code, no characters.
    /// Our own posted keys don't count. Keep it cheap: it runs inside the tap callback.
    public var onKeyActivity: (@MainActor () -> Void)?
    /// See `MissedPress`.
    public var onPressMissed: ((MissedPress) -> Void)?
    /// The app is recording (the watchdog never acts during a dictation).
    public var isDictationActive: (() -> Bool)?
    public private(set) var isRunning = false

    public var configuration: HotkeyDecider.Configuration {
        didSet {
            decider.update(configuration: configuration)
            cancelDeadlineTimer()
            watch = TriggerWatch(trigger: configuration.trigger)
            watch.restart(triggerDown: isRunning && watchedTriggerDown(), at: clock())
        }
    }

    public private(set) var decider: HotkeyDecider
    private var tapHandle: (any EventTapping)?
    private var deadlineTimer: Timer?
    private var recheckTimer: Timer?
    private let clock: @Sendable () -> TimeInterval
    private let env: Environment

    public convenience init(configuration: HotkeyDecider.Configuration,
                            clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.init(configuration: configuration, clock: clock, environment: .live)
    }

    init(configuration: HotkeyDecider.Configuration, clock: @escaping @Sendable () -> TimeInterval,
         environment: Environment) {
        self.configuration = configuration
        self.decider = HotkeyDecider(configuration: configuration)
        self.clock = clock
        self.env = environment
        self.watch = TriggerWatch(trigger: configuration.trigger)
    }

    public convenience init(trigger: HotkeyTrigger) {
        self.init(configuration: HotkeyDecider.Configuration(trigger: trigger))
    }

    public func start() throws {
        guard !isRunning else { return }
        guard let tap = env.makeTap(self) else { throw MonitorError.eventTapUnavailable }
        tapHandle = tap
        isRunning = true
        let now = clock()
        if startedAt == nil { startedAt = now }
        watch.restart(triggerDown: watchedTriggerDown(), at: now)
    }

    public func stop() {
        guard isRunning else { return }
        tapHandle = nil
        cancelDeadlineTimer()
        cancelRecheckTimer()
        decider.reset()
        liveness.reset()
        watch.restart(triggerDown: false, at: clock())
        isRunning = false
    }

    // MARK: - Health

    public enum Health: Equatable, Sendable {
        case ok
        /// The tap was switched off (without the usual `tapDisabled…` event) and is on again.
        case reenabled
        /// The tap was dead (invalidated, or deaf to key presses the system saw) and was rebuilt.
        case rebuilt(reason: String)
        /// It was dead and could not be rebuilt: the permission is gone (or needs a relaunch).
        case failed(reason: String)
    }

    /// Key downs + modifier changes the tap received (all, before filtering): compared with the
    /// system's count. Modifiers matter: a user trying fn alone produces only `flagsChanged`.
    private var tapKeyEvents: UInt64 = 0
    private var liveness = TapLiveness()
    private var lastRebuild: TimeInterval?
    private var watch: TriggerWatch
    private var phantom = PhantomModifiers()
    private var secureLog = SecureInputLog()
    private var missLog = LogThrottle(maxLines: 6, window: 600)
    private var phantomLog = LogThrottle(maxLines: 3, window: 600)
    /// A watchdog rebuild done from the recheck timer, reported by the next `checkHealth()`.
    private var deferredHealth: Health?

    // Counters for the problem report (`snapshot()`).
    private var startedAt: TimeInterval?
    private var lastEventAt: TimeInterval?
    private var lastTriggerEventAt: TimeInterval?
    private var triggerDownCount = 0
    private var pressBeganCount = 0
    private var reenabledCount = 0
    private var rebuiltCount = 0
    private var lastRebuildReason: String?
    private var healthTicks = 0
    private var phantomAcceptedCount = 0

    fileprivate func noteKeyEvent() { tapKeyEvents &+= 1 }

    /// Call every second or two while running. macOS can silently stop feeding a tap — most notably
    /// when Input Monitoring / Accessibility is toggled off and on: the tap is invalidated and never
    /// revived, and fn does nothing until the app is relaunched (0.2.3). Re-enables or rebuilds it.
    /// Also samples secure input (logged on change) and runs the held-but-unseen trigger watch.
    public func checkHealth() -> Health {
        healthTicks += 1
        if let deferred = deferredHealth {
            deferredHealth = nil
            return deferred
        }
        guard isRunning, let handle = tapHandle else { return .ok }
        if !handle.isValid { return rebuild(reason: "invalidated") }
        if !handle.isEnabled {
            handle.enable()
            if handle.isEnabled {
                reenabledCount += 1
                // The release of a hold may have been lost while the tap was off: end it like
                // `reenableTap` and `rebuild` do.
                dispatch(decider.reconcile(triggerHeld: triggerFlagDown(), at: clock()))
                return .reenabled
            }
            return rebuild(reason: "stays disabled")
        }
        let now = clock()
        let secure = env.secureInput()
        if let line = secureLog.observe(secure, at: now) { env.log(line) }
        let modifiers = env.systemModifiers()
        phantom.observe(system: modifiers, at: now)
        if liveness.evaluate(systemKeyDowns: env.systemKeyEvents(), tapKeyDowns: tapKeyEvents, secureInput: secure) {
            // A false alarm (exotic key source) must not rebuild the tap every tick.
            if let last = lastRebuild, now - last < 30 {} else { return rebuild(reason: "missed key presses") }
        }
        return runWatch(now: now, modifiers: modifiers, secure: secure)
    }

    /// The recheck timer fired (or a test drives it): evaluate the held trigger again.
    func recheckWatch() {
        recheckTimer = nil
        guard isRunning else { return }
        let health = runWatch(now: clock(), modifiers: env.systemModifiers(), secure: env.secureInput())
        if health != .ok { deferredHealth = health }
    }

    private func runWatch(now: TimeInterval, modifiers: KeyModifiers, secure: Bool) -> Health {
        let down = watchedTriggerDown()
        let observation = TriggerWatch.Observation(
            now: now, triggerDown: down, systemModifiers: modifiers,
            deciderIdle: decider.state == .idle, dictationActive: isDictationActive?() ?? false, secureInput: secure,
            ordinaryKeyDown: down && ordinaryKeyDown())
        switch watch.evaluate(observation) {
        case .none:
            return .ok
        case .recheck(let at):
            scheduleRecheck(at: at)
            return .ok
        case .secureInputNotice(let finding):
            logMiss(finding, modifiers: modifiers, outcome: "secure input on, user told", now: now)
            onPressMissed?(.secureInput)
            return .ok
        case .rebuildTap(let finding):
            logMiss(finding, modifiers: modifiers, outcome: "rebuilding the tap", now: now)
            let health = rebuild(reason: "trigger held, nothing delivered")
            if case .rebuilt = health { onPressMissed?(.tapRebuilt) }
            return health
        case .logOnly(let finding):
            logMiss(finding, modifiers: modifiers, outcome: "no action", now: now)
            return .ok
        }
    }

    /// One line per physical press at most (the watch fires once per press), rate-limited on top.
    /// Modifier names only, never key codes.
    private func logMiss(_ finding: TriggerWatch.Finding, modifiers: KeyModifiers, outcome: String, now: TimeInterval) {
        guard case .log(let suppressed) = missLog.allow(at: now) else { return }
        env.log("Hotkey: trigger held, no press recognised — \(HotkeySnapshot.describe(finding)); "
                + "system modifiers: \(modifiers.subtracting(.fn).names); \(outcome)"
                + (suppressed > 0 ? " (+\(suppressed) not logged)" : ""))
    }

    private func rebuild(reason: String) -> Health {
        lastRebuild = clock()
        rebuiltCount += 1
        lastRebuildReason = reason
        let session = decider.state
        tapHandle = nil
        isRunning = false
        liveness.reset()
        do {
            try start()
        } catch {
            cancelDeadlineTimer()
            decider.reset()
            return .failed(reason: reason)
        }
        // The release of a hold may have been lost with the old tap: end it like `reenableTap` does.
        let actions = decider.reconcile(triggerHeld: triggerFlagDown(), at: clock())
        dispatch(actions)
        return .rebuilt(reason: "\(reason); session \(Self.label(session))")
    }

    // MARK: - Diagnostics

    /// What the Settings indicator shows: does the system see the trigger, did the tap deliver it, did
    /// the decider take it. nil when the tap is not running (or for a combo trigger).
    public func liveStatus() -> TriggerWatch.LiveStatus? {
        guard isRunning, configuration.trigger.modifierKeyCode != nil else { return nil }
        let now = clock()
        // A key carrying the fn flag (arrows, Home/End…) is not the trigger: show «not pressed».
        let down = watchedTriggerDown() && !ordinaryKeyDown()
        watch.observe(triggerDown: down, at: now)
        return watch.liveStatus(triggerDown: down, systemModifiers: env.systemModifiers(), secureInput: env.secureInput())
    }

    /// For the problem report: counts and ages only.
    public func snapshot() -> HotkeySnapshot {
        let now = clock()
        var s = HotkeySnapshot()
        s.tapExists = isRunning && tapHandle != nil
        s.tapEnabled = s.tapExists && (tapHandle?.isValid ?? false) && (tapHandle?.isEnabled ?? false)
        s.secureInputNow = env.secureInput()
        s.secureInputOnFor = secureLog.onSince.map { now - $0 }
        s.secureInputOnCount = secureLog.onCount
        s.secureInputTotalSeconds = secureLog.totalOnSeconds(at: now)
        s.decider = Self.label(decider.state)
        s.secondsRunning = startedAt.map { now - $0 }
        s.secondsSinceAnyEvent = lastEventAt.map { now - $0 }
        s.secondsSinceTriggerEvent = lastTriggerEventAt.map { now - $0 }
        s.triggerDownCount = triggerDownCount
        s.pressBeganCount = pressBeganCount
        s.reenabledCount = reenabledCount
        s.rebuiltCount = rebuiltCount
        s.lastRebuildReason = lastRebuildReason
        s.healthTicks = healthTicks
        s.unseenSystemKeyEvents = liveness.unseenCount
        s.missedPressCount = watch.missedPresses
        if let miss = watch.lastMiss {
            s.lastMiss = .init(finding: miss.finding, secondsAgo: now - miss.at)
            s.missedSinceLastPress = miss.at > (watch.lastRecognisedAt ?? -.infinity)
        }
        s.phantomAcceptedCount = phantomAcceptedCount
        s.systemModifiersNow = env.systemModifiers()
        s.phantomNow = phantom.phantom(at: now)
        return s
    }

    // MARK: - Events

    /// Feeds an event through the same path as the tap (the tap callback, tests and debugging UIs).
    public func inject(_ event: KeyInput) {
        let now = clock()
        let input = noteDelivered(event, at: now)
        let before = decider.state
        let actions = decider.handle(input, at: now)
        if isTriggerDown(input), decider.state != before, decider.state != .idle {
            watch.notePressRecognized(at: now)
        }
        dispatch(actions)
    }

    /// Counts and watches what the tap delivered; returns the event with phantom modifiers removed
    /// from a trigger event (see `PhantomModifiers`; the decider's clean-press rule itself is unchanged).
    private func noteDelivered(_ event: KeyInput, at now: TimeInterval) -> KeyInput {
        lastEventAt = now
        let trigger = configuration.trigger
        let triggerKey: UInt16? = switch trigger {
        case .combo(let keyCode, _): keyCode
        default: trigger.modifierKeyCode
        }
        if event.keyCode == triggerKey {
            lastTriggerEventAt = now
            if isTriggerDown(event), !event.isRepeat { triggerDownCount += 1 }
        }
        watch.note(event, at: now)
        guard event.kind == .flagsChanged else { return event }
        defer { phantom.note(eventModifiers: event.modifiers, keyCode: event.keyCode, at: now) }
        guard event.keyCode == trigger.modifierKeyCode, event.modifiers.contains(trigger.ownModifier) else { return event }
        let ghost = phantom.phantom(at: now).subtracting(trigger.ownModifier).intersection(event.modifiers)
        guard !ghost.isEmpty else { return event }
        var cleaned = event
        cleaned.modifiers.subtract(ghost)
        if decider.state == .idle {
            phantomAcceptedCount += 1
            if case .log(let suppressed) = phantomLog.allow(at: now) {
                env.log("Hotkey: trigger taken although \(ghost.names) is reported held for a long time with no key events"
                        + (suppressed > 0 ? " (+\(suppressed) not logged)" : ""))
            }
        }
        return cleaned
    }

    /// The trigger key going down in this event (any other modifiers).
    private func isTriggerDown(_ event: KeyInput) -> Bool {
        switch configuration.trigger {
        case .combo(let keyCode, _):
            return event.kind == .keyDown && event.keyCode == keyCode
        default:
            return event.kind == .flagsChanged && event.keyCode == configuration.trigger.modifierKeyCode
                && event.modifiers.contains(configuration.trigger.ownModifier)
        }
    }

    /// Drops the in-flight key session without emitting anything: the app refused to start recording
    /// (no permission, model loading) or the recording ended on its own (length cap). Otherwise the
    /// decider would still be `.locked`/`.pressed` and swallow the user's next press as a "stop".
    /// A trigger key still physically down is ignored until released and pressed again.
    public func resetSession() {
        cancelDeadlineTimer()
        decider.reset()
    }

    /// See `HotkeyDecider.dropSessionIfNotRecording(appIsRecording:)`.
    public func syncSession(appIsRecording: Bool) {
        if decider.dropSessionIfNotRecording(appIsRecording: appIsRecording) { cancelDeadlineTimer() }
    }

    // MARK: - Tap plumbing

    /// macOS turns a tap off when its callback is slow (`tapDisabledByTimeout`, e.g. the main thread
    /// was busy starting the audio engine) or on secure input (`…ByUserInput`). Turn it back on and
    /// catch up with what was missed meanwhile: a hold whose key is no longer down ends like a
    /// normal release, so the session never ends silently and never stays stuck.
    fileprivate func reenableTap(after type: CGEventType) {
        tapHandle?.enable()
        reenabledCount += 1
        let reason = type == .tapDisabledByTimeout ? "timeout" : "userInput"
        let session = decider.state
        let actions = decider.reconcile(triggerHeld: triggerFlagDown(), at: clock())
        env.log("Hotkey: event tap disabled (\(reason)), re-enabled; session \(Self.label(session))"
                + (actions.isEmpty ? "" : ", trigger released meanwhile → \(actions.map { "\($0)" }.joined(separator: ","))"))
        dispatch(actions)
    }

    /// Physical state of the trigger right now (not from the event stream), as the decider's
    /// reconcile has always read it: the modifier flag for modifier triggers.
    private func triggerFlagDown() -> Bool {
        switch configuration.trigger {
        case .combo(let keyCode, _):
            return env.keyIsDown(keyCode)
        default:
            return env.systemModifiers().contains(configuration.trigger.ownModifier)
        }
    }

    /// Physical state for the watch: fn by its flag (fn has no twin), right ⌥/⌘ by their own key, so
    /// holding the left twin is not taken for the trigger.
    private func watchedTriggerDown() -> Bool {
        switch configuration.trigger {
        case .fn: return env.systemModifiers().contains(.fn)
        case .rightOption, .rightCommand: return env.keyIsDown(configuration.trigger.modifierKeyCode ?? 0)
        case .combo(let keyCode, _): return env.keyIsDown(keyCode)
        }
    }

    /// Any ordinary (non-modifier) key physically down right now. The tap cannot answer this when it
    /// matters most (secure input hides keys from it), and the system has no «any key down» query, so this
    /// asks the system's key state per virtual key code (`KeyCode.ordinary`, < 128), stopping at the first
    /// key down. Only called while the trigger already reads down (rare; one scan per tick or recheck).
    /// The answer is a Bool: which key it was is never kept or logged.
    private func ordinaryKeyDown() -> Bool {
        KeyCode.ordinary.contains { env.keyIsDown($0) }
    }

    static func label(_ state: HotkeyDecider.State) -> String {
        switch state {
        case .idle: "idle"
        case .pressed: "held"
        case .awaitingSecondTap: "awaitingSecondTap"
        case .locked: "handsFree"
        case .waitingRelease: "waitingRelease"
        }
    }

    /// Translates a tap event into the decider's vocabulary. nil for events we don't care about,
    /// including the ones we posted ourselves (⌘V, typed text).
    nonisolated static func keyInput(from event: CGEvent, type: CGEventType) -> KeyInput? {
        let kind: KeyInput.Kind
        switch type {
        case .keyDown: kind = .keyDown
        case .keyUp: kind = .keyUp
        case .flagsChanged: kind = .flagsChanged
        default: return nil
        }
        if event.getIntegerValueField(.eventSourceUserData) == CGKeyEventPoster.sourceUserData { return nil }
        let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        return KeyInput(kind, keyCode: keyCode, modifiers: KeyModifiers(event.flags), isRepeat: isRepeat)
    }

    /// Return (36) or keypad Enter (76) pressed by the user: not ours, not auto-repeat, not with Shift.
    nonisolated static func isReturnKeyDown(_ event: CGEvent, type: CGEventType) -> Bool {
        guard type == .keyDown else { return false }
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        guard keyCode == 36 || keyCode == 76 else { return false }
        guard event.getIntegerValueField(.eventSourceUserData) != CGKeyEventPoster.sourceUserData,
              event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return false }
        return !event.flags.contains(.maskShift)
    }

    /// A key other than Return/Enter went down from the user (not one we posted). Shift+Return counts
    /// (a newline edits the text).
    nonisolated static func isTypingKeyDown(_ event: CGEvent, type: CGEventType) -> Bool {
        guard type == .keyDown,
              event.getIntegerValueField(.eventSourceUserData) != CGKeyEventPoster.sourceUserData else { return false }
        return !isReturnKeyDown(event, type: type)
    }

    fileprivate func noteReturnKey() { onReturnKey?() }
    fileprivate func noteKeyActivity() { onKeyActivity?() }

    private func dispatch(_ actions: [HotkeyAction]) {
        for action in actions {
            if action == .pressBegan { pressBeganCount += 1 }
            onAction?(action)
        }
        scheduleDeadlineTimer()
    }

    private func scheduleDeadlineTimer() {
        cancelDeadlineTimer()
        guard let deadline = decider.nextDeadline else { return }
        let delay = max(0.001, deadline - clock())
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.deadlineTimer = nil
                self.dispatch(self.decider.tick(at: self.clock()))
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        deadlineTimer = timer
    }

    private func cancelDeadlineTimer() {
        deadlineTimer?.invalidate()
        deadlineTimer = nil
    }

    /// One-shot, only while a held trigger looks unseen: costs nothing when idle.
    private func scheduleRecheck(at deadline: TimeInterval) {
        guard env.schedulesRechecks else { return }
        cancelRecheckTimer()
        let timer = Timer(timeInterval: max(0.01, deadline - clock()), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.recheckWatch() }
        }
        RunLoop.main.add(timer, forMode: .common)
        recheckTimer = timer
    }

    private func cancelRecheckTimer() {
        recheckTimer?.invalidate()
        recheckTimer = nil
    }
}

/// What `HotkeyMonitor` needs from a keyboard tap (a fake in tests).
protocol EventTapping: AnyObject {
    var isValid: Bool { get }
    var isEnabled: Bool { get }
    func enable()
}

/// Owns the mach port + run loop source; tears them down in its own (nonisolated) deinit: disabled,
/// source removed, port invalidated (without the last step a rebuilt tap left the old one registered).
final class EventTapHandle: EventTapping, @unchecked Sendable {
    private let port: CFMachPort
    private let source: CFRunLoopSource
    private let setEnabled: (CFMachPort, Bool) -> Void
    private let readEnabled: (CFMachPort) -> Bool

    init(port: CFMachPort,
         setEnabled: @escaping (CFMachPort, Bool) -> Void = { CGEvent.tapEnable(tap: $0, enable: $1) },
         readEnabled: @escaping (CFMachPort) -> Bool = { CGEvent.tapIsEnabled(tap: $0) }) {
        self.port = port
        self.setEnabled = setEnabled
        self.readEnabled = readEnabled
        self.source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        setEnabled(port, true)
    }

    func enable() { setEnabled(port, true) }
    var isEnabled: Bool { readEnabled(port) }
    var isValid: Bool { CFMachPortIsValid(port) }

    deinit {
        setEnabled(port, false)
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        CFMachPortInvalidate(port)
    }
}

/// C callback: runs on the main run loop because the tap source is added there.
private let hotkeyTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(userInfo).takeUnretainedValue()
    switch type {
    case .tapDisabledByTimeout, .tapDisabledByUserInput:
        MainActor.assumeIsolated { monitor.reenableTap(after: type) }
    default:
        if type == .keyDown || type == .flagsChanged { MainActor.assumeIsolated { monitor.noteKeyEvent() } }
        if HotkeyMonitor.isReturnKeyDown(event, type: type) {
            MainActor.assumeIsolated { monitor.noteReturnKey() }
        } else if HotkeyMonitor.isTypingKeyDown(event, type: type) {
            MainActor.assumeIsolated { monitor.noteKeyActivity() }
        }
        if let input = HotkeyMonitor.keyInput(from: event, type: type) {
            MainActor.assumeIsolated { monitor.inject(input) }
        }
    }
    return Unmanaged.passUnretained(event)
}

public extension KeyModifiers {
    init(_ flags: CGEventFlags) {
        var mods: KeyModifiers = []
        if flags.contains(.maskShift) { mods.insert(.shift) }
        if flags.contains(.maskControl) { mods.insert(.control) }
        if flags.contains(.maskAlternate) { mods.insert(.option) }
        if flags.contains(.maskCommand) { mods.insert(.command) }
        if flags.contains(.maskSecondaryFn) { mods.insert(.fn) }
        self = mods
    }
}
