import Foundation

/// How one dictation ended. Every recording that `DictationController` starts ends in exactly one of
/// these, and each is logged (`DictationController.log`) — so a dictation that vanished leaves a line.
/// Never carries text: only reasons, codes and durations.
public enum DictationOutcome: Sendable, Equatable {
    /// Pasted into the app it was dictated in.
    case inserted
    /// Could not be pasted; left on the clipboard and kept in history. Reason: `targetChanged` or
    /// `insertFailed.<error code>`.
    case clipboard(reason: String)
    /// The recognizer returned nothing (its `Transcription.notes` say why: silence gate, no-speech
    /// windows, output filter rule).
    case emptyTranscription
    /// The cleaner removed everything (e.g. only fillers were said).
    case emptyAfterCleaning
    /// Shorter than `Config.minimumDuration`: an accidental tap. Not transcribed.
    case tooShort
    /// Nothing above `Config.silenceRMSThreshold`. Not transcribed.
    case silent
    /// The recording was cancelled; `keptForUndo` when its audio is held for «Вернуть».
    case cancelledRecording(DictationCancelReason, keptForUndo: Bool)
    /// Cancelled while being transcribed / inserted. `pasteSent`: ⌘V was already out (kept in history).
    case cancelledProcessing(DictationCancelReason, pasteSent: Bool)
    /// The pipeline (or the recorder at start) threw. `code` is `ErrorCode.code(for:)`.
    case failed(code: String)

    /// Short, stable token for logs.
    public var label: String {
        switch self {
        case .inserted: "inserted"
        case .clipboard(let reason): "clipboard(\(reason))"
        case .emptyTranscription: "dropped.emptyTranscription"
        case .emptyAfterCleaning: "dropped.emptyAfterCleaning"
        case .tooShort: "dropped.tooShort"
        case .silent: "dropped.silent"
        case .cancelledRecording(let reason, let kept): "cancelled(\(reason.rawValue))\(kept ? ", kept for undo" : "")"
        case .cancelledProcessing(let reason, let sent): "cancelledWhileProcessing(\(reason.rawValue))\(sent ? ", paste already sent" : "")"
        case .failed(let code): "failed(\(code))"
        }
    }
}

/// Why a dictation was cancelled.
public enum DictationCancelReason: String, Sendable, Equatable {
    /// Esc.
    case escape
    /// Another key was pressed right after the trigger went down (the user meant a shortcut).
    case otherKey
    /// The hotkey or activation mode was changed in Settings.
    case settingsChanged
    /// The speech model was switched or deleted.
    case modelChanged
    /// The app is quitting.
    case quit
    /// A second cancel / anything else.
    case other
}

/// Why a recording stopped (and went on to be transcribed).
public enum DictationStopReason: String, Sendable, Equatable {
    /// Trigger released (hold-to-talk).
    case release
    /// Stop-tap in hands-free mode.
    case stopTap
    /// Recording length cap.
    case lengthCap
    /// The HUD's stop button.
    case button
    /// The Mac is going to sleep: what was said so far is transcribed rather than left hanging.
    case systemSleep
    case other
}
