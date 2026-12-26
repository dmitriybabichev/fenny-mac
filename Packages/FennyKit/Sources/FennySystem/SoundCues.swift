import AppKit
import os

/// Quiet start/stop/cancel cues: Fenny's own single-hit sounds bundled in the app
/// (FennyStart.wav / FennyStop.wav / FennyCancel.wav, derived from the system Tink/Pop/Bottle),
/// falling back to the system sounds if the files are missing. Off unless `isEnabled`.
///
/// `play` never waits for the sound device: the cue is handed to a private queue. Starting a sound
/// can block for many seconds (a Bluetooth headset switching profiles right after the microphone
/// was released held `NSSound.play()` for 21 s), and the caller is the main thread, which also
/// runs the HUD and the hotkey event tap. Cues asked for while one is still stuck are dropped.
@MainActor
public final class SoundCues {
    public enum Cue: String, CaseIterable, Sendable {
        case start, stop, cancel

        /// Sound file in the app bundle, if this cue has its own.
        var bundledFileName: String? {
            switch self {
            case .start: "FennyStart"
            case .stop: "FennyStop"
            case .cancel: "FennyCancel"
            }
        }

        /// Names from /System/Library/Sounds (fallback).
        var systemSoundName: NSSound.Name {
            switch self {
            case .start: "Tink"
            case .stop: "Pop"
            case .cancel: "Bottle"
            }
        }
    }

    public var isEnabled: Bool
    /// 0...1; system cues are loud, so default low.
    public var volume: Float

    private let output: @Sendable (Cue, Float) -> Void
    private let queue = DispatchQueue(label: "app.fenny.sound-cues", qos: .userInitiated)
    private let busy = OSAllocatedUnfairLock(initialState: false)

    public convenience init(isEnabled: Bool = false, volume: Float = 0.2) {
        let player = SystemSoundPlayer()
        self.init(isEnabled: isEnabled, volume: volume, output: player.play)
    }

    /// `output` plays one cue at the given volume (the tests pass their own).
    init(isEnabled: Bool, volume: Float, output: @escaping @Sendable (Cue, Float) -> Void) {
        self.isEnabled = isEnabled
        self.volume = volume
        self.output = output
    }

    public func play(_ cue: Cue) {
        guard isEnabled else { return }
        let free = busy.withLock { busy in
            if busy { return false }
            busy = true
            return true
        }
        guard free else { return }
        queue.async { [output, busy, volume] in
            output(cue, volume)
            busy.withLock { $0 = false }
        }
    }
}

/// Plays the cues with `NSSound`. Used only on the `SoundCues` queue.
private final class SystemSoundPlayer: @unchecked Sendable {
    private var cache: [SoundCues.Cue: NSSound] = [:]

    func play(_ cue: SoundCues.Cue, volume: Float) {
        guard let sound = sound(for: cue) else { return }
        sound.volume = volume
        if sound.isPlaying { sound.stop() }
        sound.play()
    }

    private func sound(for cue: SoundCues.Cue) -> NSSound? {
        if let cached = cache[cue] { return cached }
        let bundled = cue.bundledFileName
            .flatMap { Bundle.main.url(forResource: $0, withExtension: "wav") }
            .flatMap { NSSound(contentsOf: $0, byReference: true) }
        guard let sound = bundled ?? NSSound(named: cue.systemSoundName) else { return nil }
        cache[cue] = sound
        return sound
    }
}
