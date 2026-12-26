import Foundation

/// Which key starts a dictation.
public enum HotkeyTrigger: Sendable, Hashable, Codable {
    /// Fn / Globe pressed alone. Needs System Settings → Keyboard → "Press 🌐 key to: Do Nothing".
    case fn
    case rightOption
    case rightCommand
    /// Any key with an exact modifier set, e.g. Control+Space.
    case combo(keyCode: UInt16, modifiers: KeyModifiers)

    /// Key code of the modifier that acts as the trigger (nil for combos).
    var modifierKeyCode: UInt16? {
        switch self {
        case .fn: KeyCode.fn
        case .rightOption: KeyCode.rightOption
        case .rightCommand: KeyCode.rightCommand
        case .combo: nil
        }
    }

    /// Flag the trigger modifier itself contributes to the modifier state.
    var ownModifier: KeyModifiers {
        switch self {
        case .fn: .fn
        case .rightOption: .option
        case .rightCommand: .command
        case .combo(_, let mods): mods
        }
    }
}

public enum HotkeyAction: Sendable, Equatable {
    /// Trigger went down: start recording now.
    case pressBegan
    /// Dictation finished: stop recording and transcribe. Sent on release in hold mode, after a lone
    /// short tap once the double-tap window expires, or on the stop-tap in locked mode.
    case pressEnded
    /// Second short tap arrived in time: keep recording hands-free until the next tap.
    case doubleTap
    /// Another key was pressed right after the trigger went down (within `chordCancelWindow`: the user
    /// meant Fn+F5, Option+letter...): drop the recording (it is kept for undo).
    case chordCancelled
    /// Another key was pressed while the trigger had been held longer than `chordCancelWindow`: the
    /// recording goes on. Informational (for the log), once per session.
    case chordIgnored
    /// Escape pressed while recording: drop the recording.
    case cancel
}

/// Pure hold-to-talk state machine. Feed it `KeyInput`s with timestamps (seconds, monotonic) and call
/// `tick(at:)` when `nextDeadline` passes. Nothing here touches CoreGraphics; see `HotkeyMonitor`.
public struct HotkeyDecider: Sendable {
    public struct Configuration: Sendable, Equatable {
        public var trigger: HotkeyTrigger
        /// Off → every release emits `.pressEnded` immediately (no 350 ms wait for short taps).
        public var doubleTapEnabled: Bool
        /// A press shorter than this counts as a "tap" that may become a double tap.
        public var tapMaxDuration: TimeInterval
        /// Max gap between the first tap's release and the second tap's press.
        public var doubleTapWindow: TimeInterval
        /// Another key within this long after the trigger went down means "shortcut, not dictation"
        /// and cancels. Later, the user is clearly dictating: a stray key must not throw away a long
        /// recording, so it is ignored (Esc still cancels).
        public var chordCancelWindow: TimeInterval
        /// After the stop-tap of a hands-free session, a press this soon is part of the stop gesture
        /// (a double tap to stop), not the start of a new dictation.
        public var restartCooldown: TimeInterval

        public init(trigger: HotkeyTrigger, doubleTapEnabled: Bool = true,
                    tapMaxDuration: TimeInterval = 0.3, doubleTapWindow: TimeInterval = 0.35,
                    chordCancelWindow: TimeInterval = 0.5, restartCooldown: TimeInterval = 0.4) {
            self.trigger = trigger
            self.doubleTapEnabled = doubleTapEnabled
            self.tapMaxDuration = tapMaxDuration
            self.doubleTapWindow = doubleTapWindow
            self.chordCancelWindow = chordCancelWindow
            self.restartCooldown = restartCooldown
        }
    }

    public enum State: Sendable, Equatable {
        case idle
        /// Trigger held, recording.
        case pressed(since: TimeInterval)
        /// Short tap released, recording continues until the window closes or a second tap locks it.
        case awaitingSecondTap(releasedAt: TimeInterval)
        /// Hands-free recording; next trigger press stops it.
        case locked
        /// Session over but the trigger key is still physically down; wait for its release.
        case waitingRelease
    }

    public private(set) var configuration: Configuration
    public private(set) var state: State = .idle {
        didSet { if state == .idle || state == .waitingRelease { chordIgnoredReported = false } }
    }
    /// Until when a press is swallowed as part of a hands-free stop gesture.
    private var cooldownUntil: TimeInterval?
    private var chordIgnoredReported = false

    public init(configuration: Configuration) {
        self.configuration = configuration
    }

    public init(trigger: HotkeyTrigger) {
        self.init(configuration: Configuration(trigger: trigger))
    }

    /// Absolute time at which `tick(at:)` must be called (only set while awaiting a second tap).
    public var nextDeadline: TimeInterval? {
        if case .awaitingSecondTap(let releasedAt) = state {
            return releasedAt + configuration.doubleTapWindow
        }
        return nil
    }

    /// True while audio should be flowing.
    public var isRecording: Bool {
        switch state {
        case .pressed, .awaitingSecondTap, .locked: true
        case .idle, .waitingRelease: false
        }
    }

    public mutating func reset() {
        state = .idle
        cooldownUntil = nil
    }

    /// The event tap was off for a while (`tapDisabledByTimeout`/`…ByUserInput`) and may have missed
    /// the trigger's release. `triggerHeld` is the physical key state now. A hold whose key is no
    /// longer down ends like a normal release (the audio is transcribed); a hands-free session is
    /// left alone; a missed press is simply missed.
    public mutating func reconcile(triggerHeld: Bool, at now: TimeInterval) -> [HotkeyAction] {
        guard !triggerHeld else { return [] }
        switch state {
        case .pressed:
            let release: KeyInput = switch configuration.trigger {
            case .combo(let keyCode, _): KeyInput(.keyUp, keyCode: keyCode)
            default: KeyInput(.flagsChanged, keyCode: configuration.trigger.modifierKeyCode ?? 0, modifiers: [])
            }
            return handle(release, at: now)
        case .waitingRelease:
            state = .idle
            return []
        case .idle, .awaitingSecondTap, .locked:
            return []
        }
    }

    /// Call after the app handled an action. If the decider believes a session is live (pressed,
    /// awaiting a second tap, locked) but the app is not recording — it ignored the press because it
    /// was still busy transcribing, or refused to start — drop the session. Otherwise e.g. a double
    /// tap during transcription leaves the decider `.locked` and the user's next press is swallowed
    /// as the "stop" of a recording that never existed. Returns true when the session was dropped.
    @discardableResult
    public mutating func dropSessionIfNotRecording(appIsRecording: Bool) -> Bool {
        guard isRecording, !appIsRecording else { return false }
        state = .idle
        return true
    }

    /// Replaces the trigger; any in-flight session is dropped (caller should cancel recording).
    public mutating func update(configuration: Configuration) {
        self.configuration = configuration
        reset()
    }

    /// Fires deferred actions whose deadline has passed.
    public mutating func tick(at now: TimeInterval) -> [HotkeyAction] {
        guard let deadline = nextDeadline, now >= deadline else { return [] }
        state = .idle
        return [.pressEnded]
    }

    public mutating func handle(_ event: KeyInput, at now: TimeInterval) -> [HotkeyAction] {
        var actions = tick(at: now)
        actions += process(event, at: now)
        return actions
    }

    // MARK: - Internals

    private enum TriggerEvent {
        case press, release
        /// The trigger key itself, but nothing to act on (autorepeat, duplicate down event).
        case ignore
    }

    private mutating func process(_ event: KeyInput, at now: TimeInterval) -> [HotkeyAction] {
        if event.keyCode == KeyCode.globe, event.kind != .flagsChanged { return [] }
        let trigger = classify(event)
        if trigger == .ignore { return [] }

        switch state {
        case .idle:
            if trigger == .press {
                if let until = cooldownUntil, now < until {
                    // Second tap of a "double tap to stop": swallow it with its release.
                    cooldownUntil = nil
                    state = .waitingRelease
                    return []
                }
                cooldownUntil = nil
                state = .pressed(since: now)
                return [.pressBegan]
            }
            return []

        case .pressed(let since):
            switch trigger {
            case .release:
                if configuration.doubleTapEnabled, now - since <= configuration.tapMaxDuration {
                    state = .awaitingSecondTap(releasedAt: now)
                    return []
                }
                state = .idle
                return [.pressEnded]
            case .press, .ignore:
                return []
            case nil:
                break
            }
            if isEscape(event) {
                state = .waitingRelease
                return [.cancel]
            }
            if isChord(event) {
                if now - since <= configuration.chordCancelWindow {
                    state = .waitingRelease
                    return [.chordCancelled]
                }
                guard !chordIgnoredReported else { return [] }
                chordIgnoredReported = true
                return [.chordIgnored]
            }
            return []

        case .awaitingSecondTap:
            if trigger == .press {
                state = .locked
                return [.doubleTap]
            }
            if isEscape(event) {
                state = .idle
                return [.cancel]
            }
            if event.kind == .keyDown {
                state = .idle
                return [.chordCancelled]
            }
            return []

        case .locked:
            if trigger == .press {
                state = .waitingRelease
                cooldownUntil = now + configuration.restartCooldown
                return [.pressEnded]
            }
            if isEscape(event) {
                state = .idle
                return [.cancel]
            }
            return []

        case .waitingRelease:
            if trigger == .release { state = .idle }
            return []
        }
    }

    /// Decides whether the event is the trigger going down or up. A press must be "clean": no other
    /// modifiers held (Cmd+Fn is not a dictation request).
    private func classify(_ event: KeyInput) -> TriggerEvent? {
        switch configuration.trigger {
        case .fn, .rightOption, .rightCommand:
            guard event.kind == .flagsChanged, event.keyCode == configuration.trigger.modifierKeyCode else {
                return nil
            }
            let own = configuration.trigger.ownModifier
            let isDown = event.modifiers.contains(own)
            switch state {
            case .pressed, .waitingRelease:
                if !isDown { return .release }
                // Fn has no sibling key, so a lingering flag is just a duplicate event. Right Option /
                // Right Command do: the flag stays set while the left twin is held, and the key code
                // toggling is the only release signal we get.
                return configuration.trigger == .fn ? .ignore : .release
            case .idle, .awaitingSecondTap, .locked:
                let clean = event.modifiers.subtracting(own).isEmpty
                return isDown && clean ? .press : nil
            }

        case .combo(let keyCode, let required):
            guard event.keyCode == keyCode else { return nil }
            switch event.kind {
            case .keyDown:
                // Autorepeat of our own key is not a chord.
                guard !event.isRepeat else { return .ignore }
                // Apple keyboards set the Fn flag on arrows/F-keys by themselves; ignore it unless required.
                let have = required.contains(.fn) ? event.modifiers : event.modifiers.subtracting(.fn)
                guard have == required else {
                    // Same key with other modifiers: a different shortcut, not our trigger. While held
                    // (impossible for a real keyboard, but harmless) don't treat it as a chord either.
                    return state == .idle ? nil : .ignore
                }
                return .press
            case .keyUp:
                return .release
            case .flagsChanged:
                return nil
            }
        }
    }

    private func isEscape(_ event: KeyInput) -> Bool {
        event.kind == .keyDown && event.keyCode == KeyCode.escape
    }

    /// While the trigger is held: any other key going down, or (for modifier triggers) another modifier
    /// being added, means the user wanted a shortcut, not dictation.
    private func isChord(_ event: KeyInput) -> Bool {
        switch event.kind {
        case .keyDown:
            return true
        case .keyUp:
            return false
        case .flagsChanged:
            guard configuration.trigger.modifierKeyCode != nil else { return false }
            let others = event.modifiers.subtracting(configuration.trigger.ownModifier)
            return !others.isEmpty
        }
    }
}
