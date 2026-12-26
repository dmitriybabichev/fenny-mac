import Foundation

/// Finds the span of a recording that holds speech, so leading/trailing silence or room noise
/// (the user keeps holding the key after the last word) is cut before Whisper sees it. Whisper
/// fills long non-speech tails with invented outros ("Субтитры создавал DimaTorzok", "Продолжение
/// следует…"); without the tail there is nothing to fill.
///
/// Deliberately conservative: energy only (no VAD model), generous padding around the first/last
/// speech frame, a side is cut only when that saves a meaningful amount, and nothing is cut when
/// the result would be very short. Pure Swift (no MLX) so it is unit-testable.
public enum SpeechTrimmer {
    public struct Parameters: Sendable, Equatable {
        /// Analysis frame (30 ms at 16 kHz).
        public var frameSeconds: Double = 0.03
        /// A frame is speech when its RMS reaches this fraction of the loudest frame's RMS
        /// (0.05 ≈ −26 dB below the peak).
        public var relativeThreshold: Float = 0.05
        /// …and at least this absolute RMS (0.0005 ≈ −66 dBFS). Kept low on purpose: quiet recordings
        /// are common (FLEURS clips peak at ≈ 0.006 RMS) and Whisper transcribes them fine, so the
        /// relative terms must decide; a higher floor cut whole words off quiet clips.
        public var absoluteFloor: Float = 0.0005
        /// …and at least this multiple of the noise floor (10th-percentile frame RMS), so steady
        /// room noise louder than the relative threshold is still recognised as non-speech. 2 ≈ +6 dB.
        public var noiseFloorFactor: Float = 2
        /// Cap for the noise-floor term, relative to the peak (0.15 ≈ −16 dB), so a clip that is speech
        /// almost wall to wall (its "noise floor" is really the gaps between words) cannot push the
        /// threshold up to the level of a quiet last word.
        public var maxNoiseRelativeThreshold: Float = 0.15
        /// Speech must last this many consecutive frames to anchor the span (a key click or a single
        /// pop does not).
        public var minSpeechFrames: Int = 3
        /// Kept before the first speech frame.
        public var leadingPadding: Double = 0.3
        /// Kept after the last speech frame — larger, since word endings (unvoiced consonants,
        /// trailing-off syllables) are quiet.
        public var trailingPadding: Double = 0.5
        /// A side is cut only when that removes at least this much.
        public var minTrimSeconds: Double = 0.25
        /// Never leave less than this; otherwise the clip is returned untouched.
        public var minKeepSeconds: Double = 0.5
        public init() {}
    }

    public struct Result: Sendable, Equatable {
        /// Sample range to keep.
        public var range: Range<Int>
        public var leadingSeconds: Double
        public var trailingSeconds: Double
        public var isTrimmed: Bool { leadingSeconds > 0 || trailingSeconds > 0 }
    }

    public static func speechRange(_ samples: [Float], sampleRate: Double = 16_000,
                                   parameters p: Parameters = Parameters()) -> Result {
        let untouched = Result(range: 0..<samples.count, leadingSeconds: 0, trailingSeconds: 0)
        let frame = max(1, Int((p.frameSeconds * sampleRate).rounded()))
        let frameCount = samples.count / frame  // a trailing partial frame is never cut (see below)
        guard frameCount > 0, sampleRate > 0 else { return untouched }

        var rms = [Float](repeating: 0, count: frameCount)
        for f in 0..<frameCount {
            var sum: Float = 0
            for i in (f * frame)..<((f + 1) * frame) { sum += samples[i] * samples[i] }
            rms[f] = (sum / Float(frame)).squareRoot()
        }
        let peak = rms.max() ?? 0
        let noiseFloor = rms.sorted()[frameCount / 10]
        let threshold = max(p.absoluteFloor, peak * p.relativeThreshold,
                            min(noiseFloor * p.noiseFloorFactor, peak * p.maxNoiseRelativeThreshold))
        guard peak >= threshold else { return untouched }  // nothing stands out: let the decoder's gates decide

        let run = max(1, p.minSpeechFrames)
        var first: Int?
        var streak = 0
        for f in 0..<frameCount {
            streak = rms[f] >= threshold ? streak + 1 : 0
            if streak >= run { first = f - run + 1; break }
        }
        var last: Int?
        streak = 0
        for f in stride(from: frameCount - 1, through: 0, by: -1) {
            streak = rms[f] >= threshold ? streak + 1 : 0
            if streak >= run { last = f + run - 1; break }
        }
        guard let first, let last, last >= first else { return untouched }

        var start = first * frame - Int(p.leadingPadding * sampleRate)
        var end = (last + 1) * frame + Int(p.trailingPadding * sampleRate)
        start = max(0, start)
        end = min(samples.count, end)
        let minTrim = Int(p.minTrimSeconds * sampleRate)
        if start < minTrim { start = 0 }
        if samples.count - end < minTrim { end = samples.count }
        guard end - start >= Int(p.minKeepSeconds * sampleRate) else { return untouched }
        return Result(range: start..<end, leadingSeconds: Double(start) / sampleRate,
                      trailingSeconds: Double(samples.count - end) / sampleRate)
    }
}
