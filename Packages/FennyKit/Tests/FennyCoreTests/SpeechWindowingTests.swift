import Testing
@testable import FennyCore

@Suite struct SpeechWindowingTests {
    /// Speech everywhere except silent gaps at the given frames (each 30 frames ≈ 0.3 s).
    private func energies(frames: Int, pausesAt pauses: [Int]) -> [Float] {
        var e = [Float](repeating: 0.1, count: frames)
        for p in pauses { for k in p..<min(frames, p + 30) { e[k] = 0.001 } }
        return e
    }

    @Test func shortRecordingIsOneWindow() {
        #expect(SpeechWindowing.cuts(energies: energies(frames: 2500, pausesAt: []), contentFrames: 2500) == [2500])
    }

    @Test func cutsInThePauseNotAtThirtySeconds() {
        // 65 s with a pause at 26.0–26.3 s and another at 50.0–50.3 s.
        let cuts = SpeechWindowing.cuts(energies: energies(frames: 6500, pausesAt: [2600, 5000]), contentFrames: 6500)
        #expect(cuts.count == 3)
        #expect((2600..<2630).contains(cuts[0]))
        #expect((5000..<5030).contains(cuts[1]))
        #expect(cuts[2] == 6500)
        // Every window fits the model.
        var start = 0
        for c in cuts { #expect(c - start <= SpeechWindowing.maxFrames); start = c }
    }

    @Test func pauseBeforeTwentySecondsIsNotUsed() {
        // The only pause is at 12 s: too early, the cut stays within 20–30 s.
        let cuts = SpeechWindowing.cuts(energies: energies(frames: 4000, pausesAt: [1200]), contentFrames: 4000)
        #expect(cuts.first.map { (2000...3000).contains($0) } == true)
    }

    @Test func frameEnergiesAreRMSPer10ms() {
        let samples = [Float](repeating: 0.5, count: 160) + [Float](repeating: 0, count: 160) + [Float](repeating: 0.5, count: 80)
        let e = SpeechWindowing.frameEnergies(samples)
        #expect(e.count == 3)
        #expect(abs(e[0] - 0.5) < 1e-6 && e[1] == 0 && abs(e[2] - 0.5) < 1e-6)
    }
}
