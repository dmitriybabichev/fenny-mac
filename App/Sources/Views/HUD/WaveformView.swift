import SwiftUI

/// Live bars from the audio level history: newest on the right.
struct WaveformView: View {
    var levels: [Float]
    var barCount = 22
    var barWidth: CGFloat = 3
    var spacing: CGFloat = 3
    var minHeight: CGFloat = 4
    var maxHeight: CGFloat = 24
    var tint: Color = .fennyAccent
    /// While recording: a soft ripple runs along the bars during silence, so a pause still reads
    /// as "listening" instead of a frozen strip. Speech always wins (max of the two).
    var listening = false
    /// The meter (0...1 = -60...0 dBFS) window the bars span. At or below `floorLevel` (≈ -48 dBFS, near the
    /// dictation's own no-speech gate) they lie flat: a quiet room's hiss no longer holds them up. Full height at
    /// `ceilingLevel` (≈ -6 dBFS).
    var floorLevel: Float = 0.2
    var ceilingLevel: Float = 0.9
    /// Expansion inside the window (1 = linear): >1 keeps quiet input low so loud and quiet differ.
    var curve: CGFloat = 1.4
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var bars: [CGFloat] {
        let recent = Array(levels.suffix(barCount))
        let padded = Array(repeating: Float(0), count: max(0, barCount - recent.count)) + recent
        return padded.map { level in
            // Expanded (power 1.4) so the bars use their height: normal speech ≈ 45 %, loud words near the top,
            // a whisper low, and the dips between syllables are visible.
            let shaped = pow(CGFloat(max(0, min(1, (level - floorLevel) / (ceilingLevel - floorLevel)))), curve)
            return minHeight + shaped * (maxHeight - minHeight)
        }
    }

    var body: some View {
        if listening && !reduceMotion {
            // Every display frame: the idle wave is a continuous motion, 30 fps made it step.
            TimelineView(.animation) { context in
                strip(idlePhase: context.date.timeIntervalSinceReferenceDate)
            }
        } else {
            strip(idlePhase: nil)
        }
    }

    /// Silence: a soft wave runs right to left (~1.8 s per pass) and the bars it passes swell up to ≈3 pt and
    /// brighten. Drawn as a scale and an opacity — transforms render between pixels — so it glides; changing the
    /// bars' frame height snapped to whole pixels and the wave stepped. Speech always wins (the swell only lifts
    /// a bar that is lower than it).
    private func strip(idlePhase t: TimeInterval?) -> some View {
        let levelBars = bars
        // The breathing is for real silence only: it fades in once the newest bars (≈ the last half second) are
        // all at rest and fades out as soon as one lifts. Applied per bar, it also wobbled the low bars in the
        // short dips between syllables.
        let recent = levelBars.suffix(6).map { ($0 - minHeight) / max(1, maxHeight - minHeight) }.max() ?? 0
        let quiet = Double(max(0, 1 - recent / 0.08))
        return HStack(alignment: .center, spacing: spacing) {
            ForEach(Array(levelBars.enumerated()), id: \.offset) { index, height in
                let base = 0.55 + 0.45 * Double(index + 1) / Double(barCount)
                let wave: Double = t.map { 0.5 + 0.5 * sin($0 * 3.5 + Double(index) * 0.7) } ?? 0
                // How much of the swell shows: all of it on a resting bar, none once speech lifts it.
                let rest = Double(max(0, 1 - (height - minHeight) / 4)) * quiet
                let swell = minHeight + CGFloat(wave * wave) * 3
                let scale = t == nil ? 1 : max(1, 1 + (swell / height - 1) * CGFloat(rest))
                Capsule(style: .continuous)
                    .fill(tint.opacity(base * (1 - rest * 0.35 * (1 - wave))))
                    .frame(width: barWidth, height: height)
                    .scaleEffect(x: 1, y: scale, anchor: .center)
            }
        }
        .frame(height: maxHeight)
        // A little over one step (1/12 s), eased both ways: bars glide between readings instead of jumping.
        .animation(.easeInOut(duration: 0.2), value: levelBars)
        .accessibilityLabel(String(localized: "Уровень звука"))
    }
}

/// Three dots breathing in sequence — "thinking" indicator while transcribing/cleaning.
struct ThinkingDots: View {
    var tint: Color = .fennyAccent
    @State private var phase = false

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(tint)
                    .frame(width: 6, height: 6)
                    .opacity(phase ? 1 : 0.3)
                    .scaleEffect(phase ? 1 : 0.8)
                    .animation(
                        .easeInOut(duration: 0.55)
                            .repeatForever(autoreverses: true)
                            .delay(Double(index) * 0.16),
                        value: phase
                    )
            }
        }
        .onAppear { phase = true }
    }
}
