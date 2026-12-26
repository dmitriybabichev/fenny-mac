import Accelerate
import Foundation

/// Is there a voice in a recording? Looks for sustained voicing: consecutive frames that are loud
/// enough *and* periodic at a speaking pitch (60–500 Hz), as in any vowel. Room noise, fans, breath,
/// hum, key clicks and digital silence produce at most isolated "periodic" frames; a spoken word has
/// a run of them. Used by `WhisperOutputFilter` to tell a stock phrase the user really said
/// («Спасибо.») from the same phrase Whisper invents on a recording with no voice in it.
///
/// Cheap and pure (Accelerate dot products, no model), so it is unit-testable; it runs only when the
/// filter asks, and stops at the first long enough run.
///
/// Measured (`whisper-mlx-cli voicing`): every one of 205 bench speech clips (FLEURS human
/// recordings, TTS RU/EN, fillers) and TTS «Спасибо.» / «Пока.» / «Конец.» / «Thank you.» (also at
/// −30 dB) has a run of ≥ 8 frames; pink/brown/white noise at several levels, 30 s of low-pass fan
/// noise, 30 s of key clicks, breath-like bursts and 50 Hz hum have at most 3.
public enum VoicingDetector {
    public struct Parameters: Sendable, Equatable {
        /// Analysis frame (40 ms at 16 kHz: two periods of a 60 Hz voice).
        public var frameSeconds: Double = 0.04
        /// Hop between frames (30 ms).
        public var hopSeconds: Double = 0.03
        /// Pitch range searched, in Hz.
        public var minPitch: Double = 60
        public var maxPitch: Double = 500
        /// A frame is periodic when its normalized self-correlation peaks at this or more at some
        /// pitch lag (vowels: 0.8–0.99).
        public var periodicity: Float = 0.6
        /// Frames quieter than this fraction of the loudest frame are skipped (pauses, decay)…
        public var relativeFloor: Float = 0.1
        /// …and quieter than this absolute RMS (≈ −70 dBFS).
        public var absoluteFloor: Float = 0.0003
        /// Consecutive periodic frames that make a voice (5 × 30 ms ≈ 0.15 s of steady voicing).
        public var minRunFrames: Int = 5
        public init() {}
    }

    /// True when `samples` hold at least one run of `minRunFrames` voiced frames.
    public static func hasVoice(_ samples: [Float], sampleRate: Double = 16_000,
                                parameters p: Parameters = Parameters()) -> Bool {
        longestVoicedRun(samples, sampleRate: sampleRate, parameters: p, stopAt: p.minRunFrames) >= p.minRunFrames
    }

    /// Length (frames) of the longest run of voiced frames; counting stops once a run reaches `stopAt`.
    public static func longestVoicedRun(_ samples: [Float], sampleRate: Double = 16_000,
                                        parameters p: Parameters = Parameters(),
                                        stopAt: Int = .max) -> Int {
        let frame = Int(p.frameSeconds * sampleRate)
        let hop = max(1, Int(p.hopSeconds * sampleRate))
        let minLag = max(2, Int(sampleRate / p.maxPitch))
        let maxLag = min(frame / 2, Int(sampleRate / p.minPitch)) - 1
        guard frame > 0, samples.count >= frame, minLag < maxLag else { return 0 }

        let starts = Array(stride(from: 0, through: samples.count - frame, by: hop))
        var rms = [Float](repeating: 0, count: starts.count)
        samples.withUnsafeBufferPointer { s in
            for (k, start) in starts.enumerated() {
                var sumSq: Float = 0
                vDSP_svesq(s.baseAddress! + start, 1, &sumSq, vDSP_Length(frame))
                rms[k] = (sumSq / Float(frame)).squareRoot()
            }
        }
        let floor = max(p.absoluteFloor, (rms.max() ?? 0) * p.relativeFloor)
        var longest = 0
        var run = 0
        var buffer = [Float](repeating: 0, count: frame)
        for (k, start) in starts.enumerated() {
            var voiced = false
            if rms[k] >= floor {
                var mean: Float = 0
                samples.withUnsafeBufferPointer { s in vDSP_meanv(s.baseAddress! + start, 1, &mean, vDSP_Length(frame)) }
                for i in 0..<frame { buffer[i] = samples[start + i] - mean }
                voiced = bestPeriodicity(buffer, minLag: minLag, maxLag: maxLag) >= p.periodicity
            }
            run = voiced ? run + 1 : 0
            longest = max(longest, run)
            if longest >= stopAt { return longest }
        }
        return longest
    }

    /// Highest normalized self-correlation of the frame at a lag in `minLag...maxLag` that is a local
    /// maximum (a pitch period). A low tone or low-pass noise is highly correlated at every short lag
    /// without such a peak, which is why a plain maximum is not used.
    static func bestPeriodicity(_ x: [Float], minLag: Int, maxLag: Int) -> Float {
        let n = x.count
        // One lag beyond each end so a peak at the edge of the range can be recognised as a peak.
        let lags = Array((minLag - 1)...(maxLag + 1))
        var r = [Float](repeating: 0, count: lags.count)
        x.withUnsafeBufferPointer { p in
            let base = p.baseAddress!
            for (k, lag) in lags.enumerated() {
                let length = vDSP_Length(n - lag)
                var cross: Float = 0, head: Float = 0, tail: Float = 0
                vDSP_dotpr(base, 1, base + lag, 1, &cross, length)
                vDSP_svesq(base, 1, &head, length)
                vDSP_svesq(base + lag, 1, &tail, length)
                let denominator = (head * tail).squareRoot()
                r[k] = denominator > 0 ? cross / denominator : 0
            }
        }
        var best: Float = 0
        for k in 1..<(r.count - 1) where r[k] >= r[k - 1] && r[k] >= r[k + 1] {
            best = max(best, r[k])
        }
        return best
    }
}
