import Foundation

/// Where to cut a long recording into the recognizer's windows (Whisper reads at most 30 s at a time).
/// Cutting at exactly 30 s often split a word, and the model stumbled on such a seam — invented words and
/// decoding loops at the start of the next window. Each window instead ends at the quietest moment of its
/// last stretch (between `minFrames` and `maxFrames` in), i.e. in a pause between words.
public enum SpeechWindowing {
    /// Frames are 10 ms (Whisper's mel hop): 3000 = 30 s, 2000 = 20 s.
    public static let maxFrames = 3000
    public static let minFrames = 2000
    /// Loudness is judged over ~200 ms around each candidate, so a single quiet frame inside a word
    /// doesn't count as a pause.
    public static let smoothingFrames = 20

    /// Frame loudness (RMS) of 16 kHz audio, one value per 10 ms (160 samples).
    public static func frameEnergies(_ samples: [Float], hop: Int = 160) -> [Float] {
        guard hop > 0, !samples.isEmpty else { return [] }
        let count = (samples.count + hop - 1) / hop
        var energies = [Float](repeating: 0, count: count)
        samples.withUnsafeBufferPointer { s in
            for i in 0..<count {
                let start = i * hop, end = min(s.count, start + hop)
                var sum: Float = 0
                for k in start..<end { sum += s[k] * s[k] }
                energies[i] = (sum / Float(end - start)).squareRoot()
            }
        }
        return energies
    }

    /// Window end frames for `contentFrames` of audio: each window ≤ `maxFrames`; the last ends at
    /// `contentFrames`. A recording that fits one window gets one window, cut nowhere.
    public static func cuts(energies: [Float], contentFrames: Int,
                            maxFrames: Int = maxFrames, minFrames: Int = minFrames) -> [Int] {
        guard contentFrames > 0 else { return [] }
        var cuts: [Int] = []
        var start = 0
        while contentFrames - start > maxFrames {
            let lo = start + minFrames, hi = start + maxFrames
            cuts.append(quietest(energies, in: lo..<hi) ?? hi)
            start = cuts.last!
        }
        cuts.append(contentFrames)
        return cuts
    }

    /// The frame in `range` with the lowest loudness averaged over `smoothingFrames` around it; a later frame
    /// wins a tie (longer window). Nil when there is no audio data there.
    static func quietest(_ energies: [Float], in range: Range<Int>) -> Int? {
        guard !energies.isEmpty else { return nil }
        let half = smoothingFrames / 2
        var best: (frame: Int, energy: Float)?
        for frame in range where frame < energies.count {
            let from = max(0, frame - half), to = min(energies.count, frame + half)
            var sum: Float = 0
            for k in from..<to { sum += energies[k] }
            let mean = sum / Float(to - from)
            if best == nil || mean <= best!.energy { best = (frame, mean) }
        }
        return best?.frame
    }
}
