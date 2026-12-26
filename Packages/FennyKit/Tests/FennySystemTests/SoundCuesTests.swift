import Foundation
import Testing
@testable import FennySystem

/// A sound output that is stuck must never hold up the caller. `SoundCues` is called on the main
/// thread, which also runs the hotkey event tap: with a Bluetooth headset switching profiles right
/// after the microphone was released, `NSSound.play()` blocked for 21 s, the HUD froze and macOS
/// switched the tap off.
@Suite @MainActor struct SoundCuesTests {
    @Test func aStuckOutputDoesNotBlockTheCaller() async {
        let output = StuckOutput()
        let cues = SoundCues(isEnabled: true, volume: 0.2, output: output.play)
        let clock = ContinuousClock()
        let started = clock.now

        cues.play(.stop)

        #expect(clock.now - started < .milliseconds(100))
        output.release()
        await output.waitUntilFinished(1)
        #expect(output.played == [.stop])
    }

    @Test func cuesAskedForWhileOneIsStuckAreDropped() async {
        let output = StuckOutput()
        let cues = SoundCues(isEnabled: true, volume: 0.2, output: output.play)

        cues.play(.stop)
        cues.play(.start)
        cues.play(.cancel)
        output.release()
        await output.waitUntilFinished(1)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(output.played == [.stop], "late cues would play out of place once the device recovers")

        cues.play(.start)
        await output.waitUntilFinished(2)
        #expect(output.played == [.stop, .start], "cues work again after the stuck one ended")
    }

    @Test func passesTheCurrentVolume() async {
        let output = StuckOutput()
        output.release()
        let cues = SoundCues(isEnabled: true, volume: 0.2, output: output.play)
        cues.volume = 0.05

        cues.play(.start)

        await output.waitUntilFinished(1)
        #expect(output.volumes == [0.05])
    }
}

/// Stands in for the sound device: `play` does not return until `release()` (or 1 s, so a caller
/// that waits for it fails the test instead of hanging it).
private final class StuckOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var _played: [SoundCues.Cue] = []
    private var _volumes: [Float] = []
    private var finished = 0
    private var released = false

    var played: [SoundCues.Cue] { lock.withLock { _played } }
    var volumes: [Float] { lock.withLock { _volumes } }

    func play(_ cue: SoundCues.Cue, volume: Float) {
        lock.withLock { _played.append(cue); _volumes.append(volume) }
        let deadline = Date().addingTimeInterval(1)
        while !lock.withLock({ released }), Date() < deadline { Thread.sleep(forTimeInterval: 0.005) }
        lock.withLock { finished += 1 }
    }

    func release() { lock.withLock { released = true } }

    func waitUntilFinished(_ count: Int) async {
        let deadline = Date().addingTimeInterval(5)
        while lock.withLock({ finished }) < count, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}
