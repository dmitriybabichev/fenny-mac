import Foundation

/// What the hotkey layer tells us. Mirrors FennySystem's `HotkeyAction` without depending on it:
/// `cancel` covers both Escape and "another key was pressed while the trigger was held".
public enum HotkeyEvent: Sendable, Equatable {
    /// Trigger went down.
    case pressBegan
    /// Trigger released in hold mode, a lone short tap's double-tap window expired, or the
    /// stop-tap arrived while locked.
    case pressEnded
    /// Second short tap arrived in time: hands-free.
    case doubleTap
    case cancel
}

/// What the controller should do in response.
public enum DictationCommand: Sendable, Equatable {
    case pressBegan, pressEnded, toggleLock, stopRecording, cancel, ignore
}

/// Pure mapping (hotkey event, activation mode, controller state) → controller command.
///
/// The one non-obvious rule: the hotkey layer reports the stop-tap of a hands-free session as
/// `.pressEnded`, while `DictationController.pressEnded()` only ends *unlocked* recordings.
/// So `.pressEnded` while locked becomes `.stopRecording`.
public enum HotkeyRouter {
    public static func command(for event: HotkeyEvent, mode: DictationMode, state: DictationState) -> DictationCommand {
        switch (mode, event) {
        case (_, .cancel):
            return .cancel

        case (.toggle, .pressBegan):
            // One key, one meaning: every press flips recording on/off.
            return .toggleLock
        case (.toggle, .pressEnded), (.toggle, .doubleTap):
            return .ignore

        case (_, .pressBegan):
            return .pressBegan
        case (_, .pressEnded):
            if case .recording(locked: true) = state { return .stopRecording }
            return .pressEnded
        case (_, .doubleTap):
            return .toggleLock
        }
    }

    /// True when this event would begin a new recording — the moment to check readiness
    /// (permissions, model) and to capture the frontmost app that will receive the text. Also true
    /// while the previous utterance is still being processed: the next recording starts right away.
    public static func startsRecording(_ event: HotkeyEvent, mode: DictationMode, state: DictationState) -> Bool {
        if case .recording = state { return false }
        switch command(for: event, mode: mode, state: state) {
        case .pressBegan, .toggleLock: return true
        default: return false
        }
    }
}
