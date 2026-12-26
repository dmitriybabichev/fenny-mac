import Foundation
import Testing
@testable import FennyWhisperMLX

/// Synthetic signals only (no model). Real recordings were measured with `whisper-mlx-cli voicing`.
@Suite struct VoicingDetectorTests {
    static let rate = 16_000.0

    struct LCG {
        var state: UInt32
        init(seed: UInt32) { state = seed }
        mutating func next() -> Float {
            state = state &* 1_664_525 &+ 1_013_904_223
            return Float(state >> 8) / Float(1 << 24) * 2 - 1
        }
    }

    /// A vowel-like tone (pitch plus 5 harmonics), `seconds` long, between `pad` seconds of faint noise.
    static func vowel(seconds: Double, pitch: Double = 120, amplitude: Float = 0.2, pad: Double = 0.3) -> [Float] {
        var noise = LCG(seed: 1)
        let n = Int(seconds * rate), p = Int(pad * rate)
        var out = (0..<p).map { _ in noise.next() * 0.002 }
        for i in 0..<n {
            let t = Double(i) / rate
            var v = 0.0
            for h in 1...6 { v += sin(2 * .pi * pitch * Double(h) * t) / Double(h) }
            out.append(amplitude * Float(v) * 0.5 + noise.next() * amplitude * 0.01)
        }
        out += (0..<p).map { _ in noise.next() * 0.002 }
        return out
    }

    static func white(seconds: Double, amplitude: Float) -> [Float] {
        var g = LCG(seed: 7)
        return (0..<Int(seconds * rate)).map { _ in g.next() * amplitude }
    }

    /// Brown-ish (leaky integrated) noise: strongly correlated at short lags, no pitch.
    static func brown(seconds: Double) -> [Float] {
        var g = LCG(seed: 3)
        var y: Float = 0
        return (0..<Int(seconds * rate)).map { _ in
            y = 0.995 * y + g.next() * 0.02
            return y
        }
    }

    @Test func findsVoiceInAVowel() {
        #expect(VoicingDetector.hasVoice(Self.vowel(seconds: 0.4)))
        #expect(VoicingDetector.hasVoice(Self.vowel(seconds: 0.4, pitch: 220)))
        #expect(VoicingDetector.hasVoice(Self.vowel(seconds: 0.4, pitch: 85)))
        // Quiet speech (about −30 dB) is still speech.
        #expect(VoicingDetector.hasVoice(Self.vowel(seconds: 0.4, amplitude: 0.006, pad: 0)))
    }

    @Test func noVoiceInNoiseSilenceHumOrClicks() {
        #expect(!VoicingDetector.hasVoice([Float](repeating: 0, count: 48_000)))
        #expect(!VoicingDetector.hasVoice(Self.white(seconds: 3, amplitude: 0.05)))
        #expect(!VoicingDetector.hasVoice(Self.brown(seconds: 3)))
        let hum = (0..<48_000).map { Float(0.05 * sin(2 * .pi * 50 * Double($0) / Self.rate)) }
        #expect(!VoicingDetector.hasVoice(hum))
        var clicks = [Float](repeating: 0, count: 48_000)
        for start in stride(from: 0, to: clicks.count - 64, by: 5_920) {
            for i in 0..<64 { clicks[start + i] = Float(0.4 * sin(2 * .pi * 3000 * Double(i) / Self.rate)) }
        }
        #expect(!VoicingDetector.hasVoice(clicks))
    }

    @Test func aBlipIsNotAVoice() {
        // 0.08 s of tone: shorter than the 5-frame run.
        #expect(!VoicingDetector.hasVoice(Self.vowel(seconds: 0.08)))
    }

    @Test func tooShortInputIsNoVoice() {
        #expect(!VoicingDetector.hasVoice([]))
        #expect(VoicingDetector.longestVoicedRun([0.1, 0.2]) == 0)
    }
}
