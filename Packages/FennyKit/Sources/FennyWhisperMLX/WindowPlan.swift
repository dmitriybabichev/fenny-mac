import Foundation
import FennyCore

/// How a recording longer than one 30 s window is cut, defined so that it can be worked out while the
/// recording is still going on.
///
/// Every input of a window's decode depends only on audio that has already arrived by the time the window
/// "settles": its start (leading trim decided on the first 30 s block with a voice in it, see `lead`, then the
/// previous cut), its end (the quietest
/// moment 20–30 s in, `SpeechWindowing`), and its log-mel input (the window's samples plus 200 samples of real
/// context on each side). So a window transcribed during the recording is bit-for-bit the window the finished
/// recording's plan contains, and its result can be reused at release; `fingerprint` proves that it is.
///
/// Recordings whose trimmed speech fits one window have no plan (nil): they take today's one-shot path unchanged.
/// Pure Swift (no MLX), unit-tested.
public enum WindowPlan {
    /// Samples of STFT context on each side of a window (n_fft / 2).
    public static let context = WhisperAudio.nFFT / 2
    static let hop = WhisperAudio.hopLength
    /// The leading trim of a long recording is decided in blocks of this much audio (see `lead`).
    public static let leadingTrimSpan = WhisperAudio.nSamples
    /// Blocks searched for a voice before the leading trim is decided without one (2 min): bounds the work of
    /// every `settled` call and lets a recording with no voiced speech (whispering) still settle windows.
    static let leadSearchBlocks = 4
    /// Frames of audio needed past a window's earliest start + 30 s before its cut can no longer change:
    /// the cut's loudness is averaged over ±10 frames (`SpeechWindowing.smoothingFrames`).
    static let settleFrames = SpeechWindowing.maxFrames + SpeechWindowing.smoothingFrames / 2

    public struct Window: Sendable, Hashable {
        /// Content samples, in the recording's coordinates. Starts are on the 10 ms frame grid of the plan.
        public var range: Range<Int>
        /// The first window: the STFT reflects the audio at its start (as the one-shot log-mel does).
        public var reflectLeft: Bool
        /// Real samples after `range` the STFT sees (the rest of its 200 are zeros, the 30 s zero tail).
        public var rightContext: Int
    }

    /// Windows for a finished recording, or nil when its trimmed speech fits one window.
    public static func final(_ samples: [Float], trim: SpeechTrimmer.Parameters?) -> [Window]? {
        let full = trim.map { SpeechTrimmer.speechRange(samples, sampleRate: AudioBuffer.sampleRate, parameters: $0).range }
            ?? 0..<samples.count
        guard full.count / hop > SpeechWindowing.maxFrames else { return nil }
        // Decided while recording when it could be; otherwise (the recording ended first, so no window settled)
        // the one-shot trim of the whole recording.
        let start: Int
        switch lead(samples, trim: trim) {
        case .decided(let at): start = at
        case .undecided: start = full.lowerBound - full.lowerBound % hop
        }
        let end = full.upperBound
        guard end - start > hop else { return nil }
        let energies = SpeechWindowing.frameEnergies(Array(samples[start..<end]), hop: hop)
        let contentFrames = (end - start) / hop
        var windows: [Window] = []
        var from = 0
        for cut in SpeechWindowing.cuts(energies: energies, contentFrames: contentFrames) where cut > from {
            let lo = start + from * hop, hi = start + cut * hop
            windows.append(Window(range: lo..<hi, reflectLeft: from == 0, rightContext: min(context, end - hi)))
            from = cut
        }
        return windows
    }

    /// Windows of a recording in progress (`samples` = everything captured so far) that can no longer change,
    /// and the sample count at which the next one will have settled. The tail never settles.
    public static func settled(_ samples: [Float], trim: SpeechTrimmer.Parameters?) -> (windows: [Window], nextCheck: Int) {
        // Nothing can settle before the leading trim is known and 30 s + smoothing of audio follow it.
        let start: Int
        switch lead(samples, trim: trim) {
        case .decided(let at): start = at
        case .undecided(let decidable): return ([], max(decidable, settleFrames * hop + context))
        }
        let frames = (samples.count - start) / hop  // whole frames only
        let energies = SpeechWindowing.frameEnergies(Array(samples[start..<(start + frames * hop)]), hop: hop)
        var windows: [Window] = []
        var from = 0
        while frames - from >= settleFrames {
            let next = cutAfter(from, energies: energies)
            let lo = start + from * hop, hi = start + next * hop
            windows.append(Window(range: lo..<hi, reflectLeft: from == 0, rightContext: context))
            from = next
        }
        return (windows, start + (from + settleFrames) * hop)
    }

    /// The cut `SpeechWindowing.cuts` makes for the window starting at frame `from` when the audio goes on
    /// for at least `settleFrames` after it. Over exactly those frames `cuts` makes the same choice as over the
    /// whole recording: it searches [from + 20 s, from + 30 s) and averages loudness over ±10 frames, so it
    /// reads nothing before `from` + 19.9 s or past `from` + 30.1 s.
    static func cutAfter(_ from: Int, energies: [Float]) -> Int {
        let local = Array(energies[from..<(from + settleFrames)])
        return from + SpeechWindowing.cuts(energies: local, contentFrames: local.count)[0]
    }

    enum Lead: Equatable {
        /// Where the windows begin (on the frame grid).
        case decided(Int)
        /// Not known yet; it can be once the recording has this many samples.
        case undecided(Int)
    }

    /// Where a long recording's windows begin. The one-shot trim looks at the whole recording, which a recording in
    /// progress cannot do, so the lead is decided on a prefix that ends at a fixed point: the end of the first 30 s
    /// block (0–30 s, 30–60 s, …) with a voice in it (`VoicingDetector`), trimmed as a whole — so 40 s of room noise
    /// before the speech is cut, and a voiced first block gives the same start as trimming the first 30 s.
    /// With no voice in the first `leadSearchBlocks` blocks, it is decided on those. Reads nothing past the block that
    /// decides it, so a prefix and the finished recording agree once it is decided.
    static func lead(_ samples: [Float], trim: SpeechTrimmer.Parameters?) -> Lead {
        guard samples.count >= leadingTrimSpan else { return .undecided(leadingTrimSpan) }
        guard let trim else { return .decided(0) }
        var end = leadingTrimSpan
        for block in 0..<leadSearchBlocks {
            end = (block + 1) * leadingTrimSpan
            guard samples.count >= end else { return .undecided(end) }
            if VoicingDetector.hasVoice(Array(samples[(end - leadingTrimSpan)..<end]),
                                        sampleRate: AudioBuffer.sampleRate) { break }
        }
        let prefix = Array(samples.prefix(end))
        let lower = SpeechTrimmer.speechRange(prefix, sampleRate: AudioBuffer.sampleRate, parameters: trim).range.lowerBound
        return .decided(lower - lower % hop)
    }

    /// The samples the window's log-mel is computed from: 200 samples of context, the window, 200 samples of
    /// context — reflected at the first window's start, zeros past the end of the speech, exactly the span of
    /// the one-shot path's padded audio. `range.count + 400` samples.
    public static func melInput(_ samples: [Float], _ w: Window) -> [Float] {
        let lo = w.range.lowerBound, hi = w.range.upperBound
        var out: [Float] = []
        out.reserveCapacity(w.range.count + 2 * context)
        if w.reflectLeft {
            for i in stride(from: context, through: 1, by: -1) { out.append(samples[lo + i]) }
        } else {
            out.append(contentsOf: samples[(lo - context)..<lo])
        }
        out.append(contentsOf: samples[lo..<(hi + w.rightContext)])
        if w.rightContext < context { out.append(contentsOf: repeatElement(0, count: context - w.rightContext)) }
        return out
    }

    /// FNV-1a over the bit patterns of everything the window's log-mel depends on, plus its shape. Two windows
    /// with the same fingerprint decode identically.
    public static func fingerprint(_ samples: [Float], _ w: Window) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        func mix(_ v: UInt64) { h = (h ^ v) &* 0x0000_0100_0000_01b3 }
        mix(UInt64(w.range.lowerBound)); mix(UInt64(w.range.upperBound))
        mix(w.reflectLeft ? 1 : 0); mix(UInt64(w.rightContext))
        let from = w.reflectLeft ? w.range.lowerBound : w.range.lowerBound - context
        let to = w.range.upperBound + w.rightContext
        samples.withUnsafeBufferPointer { p in
            for i in from..<to { mix(UInt64(p[i].bitPattern)) }
        }
        return h
    }
}
