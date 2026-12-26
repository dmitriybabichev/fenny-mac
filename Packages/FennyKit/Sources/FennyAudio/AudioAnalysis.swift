import Foundation
import FennyCore

/// Pure DSP helpers shared by the recorder and the tests. No Apple audio APIs here.
public enum AudioAnalysis {
    /// Level meter range: anything at or below `floorDB` reads 0, 0 dBFS reads 1.
    public static let meterFloorDB: Float = -60

    /// Root mean square of a block of samples. Empty input → 0.
    public static func rms<C: Collection>(_ samples: C) -> Float where C.Element == Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for s in samples { sum += s * s }
        return (sum / Float(samples.count)).squareRoot()
    }

    /// Full-scale decibels for a linear RMS value, clamped at -160 dB for silence.
    public static func decibels(rms: Float) -> Float {
        guard rms > 0 else { return -160 }
        return max(-160, 20 * log10(rms))
    }

    /// Maps a linear RMS onto 0...1 along a dB scale (`floorDB`...0 dBFS).
    public static func normalizedLevel(rms: Float, floorDB: Float = meterFloorDB) -> Float {
        let db = decibels(rms: rms)
        let level = (db - floorDB) / -floorDB
        return min(1, max(0, level))
    }

    /// Highest RMS among consecutive frames of `frameSize` samples (last partial frame included).
    public static func peakRMS(_ samples: [Float], frameSize: Int = 160) -> Float {
        guard !samples.isEmpty, frameSize > 0 else { return 0 }
        var peak: Float = 0
        var start = 0
        while start < samples.count {
            let end = min(start + frameSize, samples.count)
            peak = max(peak, rms(samples[start..<end]))
            start = end
        }
        return peak
    }

    /// Removes leading/trailing frames whose RMS is below `thresholdDB`, keeping `padding`
    /// samples of context on either side. Fully silent input returns an empty array.
    public static func trimSilence(
        _ samples: [Float],
        thresholdDB: Float = -45,
        frameSize: Int = 160,
        padding: Int = 1_600
    ) -> [Float] {
        guard !samples.isEmpty, frameSize > 0 else { return [] }
        let threshold = pow(10, thresholdDB / 20)
        var firstLoud: Int?
        var lastLoudEnd = 0
        var start = 0
        while start < samples.count {
            let end = min(start + frameSize, samples.count)
            if rms(samples[start..<end]) >= threshold {
                if firstLoud == nil { firstLoud = start }
                lastLoudEnd = end
            }
            start = end
        }
        guard let first = firstLoud else { return [] }
        let lo = max(0, first - padding)
        let hi = min(samples.count, lastLoudEnd + padding)
        return Array(samples[lo..<hi])
    }
}

public extension AudioBuffer {
    /// See `AudioAnalysis.trimSilence`.
    func trimmingSilence(thresholdDB: Float = -45, paddingSeconds: TimeInterval = 0.1) -> AudioBuffer {
        let padding = Int(paddingSeconds * Self.sampleRate)
        return AudioBuffer(samples: AudioAnalysis.trimSilence(samples, thresholdDB: thresholdDB, padding: padding))
    }

    /// Peak RMS over 10 ms frames; useful to detect "nothing was said".
    var peakRMS: Float { AudioAnalysis.peakRMS(samples, frameSize: Int(Self.sampleRate / 100)) }
}
