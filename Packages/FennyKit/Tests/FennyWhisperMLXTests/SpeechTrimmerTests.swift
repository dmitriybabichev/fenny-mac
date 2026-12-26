import Foundation
import Testing
@testable import FennyWhisperMLX

@Suite struct SpeechTrimmerTests {
    static let rate = 16_000.0

    static func silence(_ seconds: Double) -> [Float] { [Float](repeating: 0, count: Int(seconds * rate)) }

    static func tone(_ seconds: Double, amplitude: Float = 0.2) -> [Float] {
        (0..<Int(seconds * rate)).map { amplitude * sin(Float($0) * 2 * .pi * 220 / Float(rate)) }
    }

    /// Deterministic uniform noise with the given RMS.
    static func noise(_ seconds: Double, rms: Float, seed: UInt32 = 1) -> [Float] {
        var state = seed
        let scale = rms * 3.0.squareRoot().float * 2  // uniform(-a, a) has RMS a/√3
        return (0..<Int(seconds * rate)).map { _ in
            state = state &* 1_664_525 &+ 1_013_904_223
            return (Float(state >> 8) / Float(1 << 24) - 0.5) * scale
        }
    }

    @Test func cutsTrailingSilenceKeepingPadding() {
        let audio = Self.tone(2) + Self.silence(4)
        let r = SpeechTrimmer.speechRange(audio)
        #expect(r.leadingSeconds == 0)
        #expect(abs(r.trailingSeconds - 3.5) < 0.05)  // 0.5 s of padding kept after the speech
        #expect(r.range.lowerBound == 0)
        #expect(r.range.upperBound >= Int(2.5 * Self.rate) - 480)
    }

    @Test func cutsLeadingSilenceKeepingPadding() {
        let audio = Self.silence(3) + Self.tone(2)
        let r = SpeechTrimmer.speechRange(audio)
        #expect(abs(r.leadingSeconds - 2.7) < 0.05)  // 0.3 s kept before the speech
        #expect(r.trailingSeconds == 0)
        #expect(r.range.upperBound == audio.count)
    }

    @Test func cutsLowRoomNoise() {
        let audio = Self.noise(1, rms: 0.002) + Self.tone(2) + Self.noise(3, rms: 0.002, seed: 7)
        let r = SpeechTrimmer.speechRange(audio)
        #expect(abs(r.leadingSeconds - 0.7) < 0.05)
        #expect(abs(r.trailingSeconds - 2.5) < 0.05)
    }

    /// Steady noise louder than the relative threshold (−26 dB under the peak) is caught by the
    /// noise-floor term.
    @Test func cutsSteadyNoiseAboveRelativeThreshold() {
        let audio = Self.noise(1, rms: 0.012) + (Self.tone(2) .+ Self.noise(2, rms: 0.012, seed: 3))
            + Self.noise(3, rms: 0.012, seed: 9)
        let r = SpeechTrimmer.speechRange(audio)
        #expect(r.leadingSeconds > 0.5)
        #expect(r.trailingSeconds > 2)
    }

    @Test func leavesCleanClipUntouched() {
        let audio = Self.silence(0.1) + Self.tone(3) + Self.silence(0.2)
        let r = SpeechTrimmer.speechRange(audio)
        #expect(!r.isTrimmed)
        #expect(r.range == 0..<audio.count)
    }

    /// A quiet last word (−20 dB under the rest) is speech, not tail.
    @Test func keepsQuietFinalWord() {
        let audio = Self.tone(2) + Self.silence(0.3) + Self.tone(0.4, amplitude: 0.02) + Self.silence(3)
        let r = SpeechTrimmer.speechRange(audio)
        #expect(r.range.upperBound >= Int(2.7 * Self.rate) + Int(0.5 * Self.rate) - 480)
    }

    /// A key click after the speech must not anchor the span.
    @Test func ignoresShortClickInTail() {
        var audio = Self.tone(2) + Self.silence(4)
        for i in 0..<160 { audio[Int(5 * Self.rate) + i] = 0.5 }  // 10 ms click at 5 s
        let r = SpeechTrimmer.speechRange(audio)
        #expect(abs(r.trailingSeconds - 3.5) < 0.05)
    }

    @Test func neverLeavesLessThanMinimum() {
        let audio = Self.silence(2) + Self.tone(0.15) + Self.silence(2)
        var p = SpeechTrimmer.Parameters()
        p.leadingPadding = 0.1
        p.trailingPadding = 0.1  // span would be ≈ 0.35 s
        #expect(!SpeechTrimmer.speechRange(audio, parameters: p).isTrimmed)
        p.minKeepSeconds = 0.3
        #expect(SpeechTrimmer.speechRange(audio, parameters: p).isTrimmed)
    }

    @Test func silenceAndEmptyAreUntouched() {
        #expect(!SpeechTrimmer.speechRange(Self.silence(3)).isTrimmed)
        #expect(!SpeechTrimmer.speechRange(Self.noise(3, rms: 0.01)).isTrimmed)
        #expect(SpeechTrimmer.speechRange([]).range == 0..<0)
        #expect(SpeechTrimmer.speechRange([0.1, 0.2]).range == 0..<2)
    }

    @Test func smallTrimsAreSkipped() {
        let audio = Self.silence(0.5) + Self.tone(2) + Self.silence(0.6)  // 0.2 / 0.1 s beyond padding
        #expect(!SpeechTrimmer.speechRange(audio).isTrimmed)
    }
}

private extension Double { var float: Float { Float(self) } }

infix operator .+ : AdditionPrecedence
private func .+ (a: [Float], b: [Float]) -> [Float] { zip(a, b).map { $0 + $1 } }
