import Accelerate
import Foundation

/// Voice "spectrum bars" for the recording indicator: the loudness of a few frequency bands of the latest
/// ~32 ms of audio. Display only — never stored, logged or sent, and not used for recognition.
public enum SpectrumAnalysis {
    /// Bands from 120 Hz to 4.5 kHz, log-spaced (how the ear hears pitch): where the voice carries its energy.
    /// The harshest sibilants, breath and key clicks above that are left out (6 kHz spiked the outer bars; 3.5 kHz
    /// cut too much).
    public static let bandCount = 9
    public static let lowHz: Float = 120
    public static let highHz: Float = 4500
    /// Display window per band, in dB after the tilt below: at or below `floorDB` a band reads 0, at
    /// `ceilingDB` 1. Calibrated on speech at a dictation level (≈ -25 dBFS RMS): low/mid bands sit around half
    /// height and peak near 0.85–0.9, upper bands peak around 0.65–0.9 on sibilants.
    public static let floorDB: Float = -66
    public static let ceilingDB: Float = -18
    /// Voice energy falls off above its fundamentals; this lifts the upper bands back so every bar takes part
    /// instead of the right half lying flat.
    public static let tiltDBPerOctave: Float = 6
    /// Noise gate on the frame's overall RMS: below `gateOpenDB` (room hiss, ≈ -55 dBFS) every band reads 0 — the
    /// tilt would otherwise lift hiss in the upper bands — fully open from `gateFullDB` (quiet speech).
    public static let gateOpenDB: Float = -50
    public static let gateFullDB: Float = -44

    static let log2n: vDSP_Length = 9
    public static let size = 1 << 9 // 512 samples ≈ 32 ms at 16 kHz

    /// Only ever used from the single capture thread of the one recording in progress.
    nonisolated(unsafe) private static let fft = vDSP.FFT(log2n: log2n, radix: .radix2, ofType: DSPSplitComplex.self)
    private static let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized,
                                            count: size, isHalfWindow: false)

    /// Band levels 0...1 (low → high) for the last `size` samples of `samples` (16 kHz mono).
    public static func bandLevels(_ samples: [Float], sampleRate: Float = 16_000) -> [Float] {
        guard let fft else { return Array(repeating: 0, count: bandCount) }
        var frame = [Float](repeating: 0, count: size)
        let tail = samples.suffix(size)
        frame.replaceSubrange((size - tail.count)..<size, with: tail)
        let rms = sqrt(vDSP.meanSquare(frame))
        let rmsDB = 20 * log10(max(rms, 1e-9))
        let gate = min(1, max(0, (rmsDB - gateOpenDB) / (gateFullDB - gateOpenDB)))
        guard gate > 0 else { return Array(repeating: 0, count: bandCount) }
        frame = vDSP.multiply(frame, window)

        let half = size / 2
        var real = [Float](repeating: 0, count: half)
        var imag = [Float](repeating: 0, count: half)
        var power = [Float](repeating: 0, count: half)
        real.withUnsafeMutableBufferPointer { re in
            imag.withUnsafeMutableBufferPointer { im in
                var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                frame.withUnsafeBytes { raw in
                    vDSP_ctoz(raw.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(half))
                }
                fft.forward(input: split, output: &split)
                vDSP.squareMagnitudes(split, result: &power)
            }
        }
        // Amplitude scale: a full-scale sine in one bin reads ≈ 0 dB (zrip doubles, the Hann window halves).
        let windowSum = window.reduce(0, +)
        let scale = 1 / (windowSum * windowSum)

        let binHz = sampleRate / Float(size)
        var levels = [Float](repeating: 0, count: bandCount)
        let ratio = highHz / lowHz
        for b in 0..<bandCount {
            let lo = lowHz * pow(ratio, Float(b) / Float(bandCount))
            let hi = lowHz * pow(ratio, Float(b + 1) / Float(bandCount))
            let first = max(1, Int((lo / binHz).rounded(.down)))
            let last = min(half - 1, max(first, Int((hi / binHz).rounded(.up))))
            var sum: Float = 0
            for k in first...last { sum += power[k] }
            let mean = sum / Float(last - first + 1) * scale
            let db = 10 * log10(max(mean, 1e-12)) + tiltDBPerOctave * log2(max(1, sqrt(lo * hi) / 300))
            levels[b] = min(1, max(0, (db - floorDB) / (ceilingDB - floorDB))) * gate
        }
        return levels
    }
}
