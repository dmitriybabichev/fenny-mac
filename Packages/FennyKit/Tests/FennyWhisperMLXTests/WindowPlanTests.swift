import Foundation
import Testing
@testable import FennyWhisperMLX

/// The windowing used when a recording is transcribed while it is still being recorded. The property
/// everything rests on: a window found "settled" on a prefix of the recording is exactly the window
/// the plan of the finished recording contains (same bounds, same mel input), so prefetched results
/// can be reused and the final text cannot differ from transcribing the finished recording.
@Suite struct WindowPlanTests {
    static let rate = 16_000

    /// Speech-like audio: loud tone phrases of the given lengths (seconds), each followed by a quiet
    /// pause of `pause` seconds; low noise everywhere. Deterministic.
    static func phrases(_ lengths: [Double], pause: Double = 0.45, lead: Double = 0.6, tail: Double = 0.4,
                        amplitude: Float = 0.2, seed: UInt32 = 3) -> [Float] {
        var state = seed
        func noise(_ n: Int) -> [Float] {
            (0..<n).map { _ in
                state = state &* 1_664_525 &+ 1_013_904_223
                return (Float(state >> 8) / Float(1 << 24) - 0.5) * 0.0004
            }
        }
        var out = noise(Int(lead * Double(rate)))
        for (i, len) in lengths.enumerated() {
            let n = Int(len * Double(rate))
            let f = Float(180 + 20 * (i % 5))
            let base = noise(n)
            out += (0..<n).map { k in
                // Syllable-like envelope (4 Hz) so energies vary inside a phrase.
                let env = 0.55 + 0.45 * sin(Float(k) * 2 * .pi * 4 / Float(rate))
                return base[k] + amplitude * env * sin(Float(k) * 2 * .pi * f / Float(rate))
            }
            out += noise(Int(pause * Double(rate)))
        }
        return out + noise(Int(tail * Double(rate)))
    }

    /// ~95 s of "speech" with pauses every 4–9 s.
    static let long: [Float] = phrases([6, 8.5, 4, 7, 9, 5.5, 6, 8, 4.5, 7.5, 6, 5, 8, 4])

    @Test func recordingThatFitsOneWindowHasNoPlan() {
        // Today's one-shot path handles it, untouched.
        #expect(WindowPlan.final(Self.phrases([6, 8, 5]), trim: SpeechTrimmer.Parameters()) == nil)
        #expect(WindowPlan.final(Self.phrases([6, 8, 5]), trim: nil) == nil)
    }

    @Test func trailingSilenceIsTrimmedBeforeDecidingOnWindows() {
        // 28 s of speech followed by 6 s of near-silence: 34 s raw, but one window once trimmed.
        let audio = Self.phrases([7, 7, 7, 6]) + [Float](repeating: 0.0001, count: 6 * Self.rate)
        #expect(audio.count > WhisperAudio.nSamples)
        #expect(WindowPlan.final(audio, trim: SpeechTrimmer.Parameters()) == nil)
    }

    @Test func longRecordingIsCutInPausesIntoContiguousWindows() throws {
        let audio = Self.long
        let plan = try #require(WindowPlan.final(audio, trim: SpeechTrimmer.Parameters()))
        #expect(plan.count >= 4)
        #expect(plan.first?.reflectLeft == true)
        for (a, b) in zip(plan, plan.dropFirst()) {
            #expect(a.range.upperBound == b.range.lowerBound)
            #expect(!b.reflectLeft)
            #expect(a.rightContext == WindowPlan.context)
        }
        for w in plan {
            #expect(w.range.count <= WhisperAudio.nSamples)
            #expect((w.range.lowerBound - plan[0].range.lowerBound) % WhisperAudio.hopLength == 0)
        }
        // Every cut but the last lands in a pause (the quiet stretch after a phrase).
        let energies = audio.chunked(160).map { c in (c.map { $0 * $0 }.reduce(0, +) / Float(c.count)).squareRoot() }
        for w in plan.dropLast() {
            #expect(energies[w.range.upperBound / 160] < 0.01)
        }
    }

    @Test func settledWindowsAreExactlyTheFinalPlansWindows() throws {
        let audio = Self.long
        let plan = try #require(WindowPlan.final(audio, trim: SpeechTrimmer.Parameters()))
        var seen = 0
        var count = 8_000
        while count <= audio.count {
            let s = WindowPlan.settled(Array(audio.prefix(count)), trim: SpeechTrimmer.Parameters())
            #expect(s.windows.count < plan.count, "the last window never settles before the end")
            #expect(Array(plan.prefix(s.windows.count)) == s.windows)
            #expect(s.windows.count >= seen, "settled windows never go away")
            seen = s.windows.count
            #expect(s.nextCheck > count)
            count += 12_000  // every 0.75 s
        }
        #expect(seen == plan.count - 1, "every window but the tail settles while recording")
    }

    @Test func aPauseAtTheThirtySecondEdgeIsJudgedWithTheAudioAfterIt() throws {
        // A short quiet stretch ends exactly at 30.0 s and loud speech follows; a fainter-but-real pause sits at
        // 25 s. Averaged over ±100 ms the edge is louder (it includes the speech after 30 s), so the cut goes into
        // the 25 s pause — but only if the window waits for that speech before settling.
        func tone(_ seconds: Double, _ amplitude: Float) -> [Float] {
            (0..<Int(seconds * Double(Self.rate))).map { amplitude * sin(Float($0) * 0.07) }
        }
        let audio = tone(25, 0.2) + tone(0.3, 0.028) + tone(4.55, 0.2) + tone(0.15, 0.0007) + tone(15, 0.2)
        let plan = try #require(WindowPlan.final(audio, trim: nil))
        #expect((25 * Self.rate..<(Self.rate * 253 / 10)).contains(plan[0].range.upperBound))
        var count = 30 * Self.rate
        while count <= audio.count {
            let s = WindowPlan.settled(Array(audio.prefix(count)), trim: nil)
            if let first = s.windows.first { #expect(first == plan[0]) }
            count += 160
            if count > 31 * Self.rate { break }
        }
    }

    @Test func nothingSettlesInTheFirstThirtySeconds() {
        let audio = Self.long
        let s = WindowPlan.settled(Array(audio.prefix(29 * Self.rate)), trim: SpeechTrimmer.Parameters())
        #expect(s.windows.isEmpty)
        #expect(s.nextCheck >= WhisperAudio.nSamples)
    }

    @Test func nextCheckIsWhereTheNextWindowSettles() {
        let audio = Self.long
        // Before 30 s the leading trim is unknown, so the first estimate may be early, never late.
        let early = WindowPlan.settled(Array(audio.prefix(20 * Self.rate)), trim: SpeechTrimmer.Parameters())
        #expect(early.nextCheck <= WindowPlan.settled(Array(audio.prefix(WhisperAudio.nSamples)), trim: SpeechTrimmer.Parameters()).nextCheck)
        // From then on it is exact: one sample less and the next window has not settled yet.
        var s = WindowPlan.settled(Array(audio.prefix(WhisperAudio.nSamples)), trim: SpeechTrimmer.Parameters())
        var settled = s.windows.count
        while s.nextCheck <= audio.count {
            let before = WindowPlan.settled(Array(audio.prefix(s.nextCheck - 1)), trim: SpeechTrimmer.Parameters())
            let at = WindowPlan.settled(Array(audio.prefix(s.nextCheck)), trim: SpeechTrimmer.Parameters())
            #expect(before.windows.count == settled)
            #expect(at.windows.count == settled + 1)
            settled = at.windows.count
            s = at
        }
        #expect(settled >= 3)
    }

    @Test func leadingTrimOfALongRecordingDependsOnlyOnItsFirstThirtySeconds() throws {
        // Same first 40 s, then much louder speech: the plan must start at the same sample, or windows
        // settled during the recording could not match the final plan.
        let quiet = Self.phrases([6, 8.5, 4, 7, 9, 5.5, 6], lead: 2.0, amplitude: 0.05)
        let loud = quiet + Self.phrases([8, 7, 9, 6], lead: 0.2, amplitude: 0.6, seed: 9)
        let same = quiet + Self.phrases([8, 7, 9, 6], lead: 0.2, amplitude: 0.05, seed: 9)
        let a = try #require(WindowPlan.final(loud, trim: SpeechTrimmer.Parameters()))
        let b = try #require(WindowPlan.final(same, trim: SpeechTrimmer.Parameters()))
        #expect(a[0].range.lowerBound == b[0].range.lowerBound)
        #expect(a[0].range.lowerBound > 0, "the 2 s of leading silence is trimmed")
    }

    /// Room noise (fan, street): random, never periodic at a speaking pitch. Deterministic.
    static func roomNoise(_ seconds: Double, amplitude: Float = 0.004, seed: UInt32 = 77) -> [Float] {
        var state = seed
        return (0..<Int(seconds * Double(rate))).map { _ in
            state = state &* 1_664_525 &+ 1_013_904_223
            return (Float(state >> 8) / Float(1 << 24) - 0.5) * 2 * amplitude
        }
    }

    /// The invariant for any audio: every window settled on a prefix is the finished recording's window.
    static func expectSettledMatchesFinal(_ audio: [Float], step: Int = 12_000,
                                          sourceLocation: SourceLocation = #_sourceLocation) -> [WindowPlan.Window]? {
        let trim = SpeechTrimmer.Parameters()
        let plan = WindowPlan.final(audio, trim: trim) ?? []
        var seen = 0
        var count = 8_000
        while count <= audio.count {
            let s = WindowPlan.settled(Array(audio.prefix(count)), trim: trim)
            #expect(s.windows.count < max(plan.count, 1), "the last window never settles", sourceLocation: sourceLocation)
            #expect(Array(plan.prefix(s.windows.count)) == s.windows, "at \(count)", sourceLocation: sourceLocation)
            #expect(s.windows.count >= seen, sourceLocation: sourceLocation)
            #expect(s.nextCheck > count, sourceLocation: sourceLocation)
            seen = s.windows.count
            count += step
        }
        return plan.isEmpty ? nil : plan
    }

    /// 40 s of room noise, then 45 s of speech: the first 30 s hold no voice, so the noise must not become a
    /// window of its own (before transcribe-while-recording the whole lead was trimmed; deciding the trim on the
    /// first 30 s alone made window 1 = 0–28 s of noise).
    @Test func aLeadOfThirtySecondsOrMoreOfNoiseIsTrimmed() throws {
        let audio = Self.roomNoise(40) + Self.phrases([7, 8, 6, 9, 7, 5], lead: 0.1)
        let plan = try #require(WindowPlan.final(audio, trim: SpeechTrimmer.Parameters()))
        #expect(plan[0].range.lowerBound >= 39 * Self.rate, "starts in the last second of the noise")
        #expect(plan[0].range.lowerBound <= 40 * Self.rate)
        #expect(plan[0].reflectLeft)
    }

    @Test func aNoiseLeadKeepsSettledWindowsEqualToTheFinalPlan() throws {
        let audio = Self.roomNoise(40) + Self.phrases([7, 8, 6, 9, 7, 5, 8, 6], lead: 0.1)
        let plan = try #require(Self.expectSettledMatchesFinal(audio, step: 24_000))
        #expect(plan[0].range.lowerBound >= 39 * Self.rate)
        // Transcribe-while-recording still works: windows settle once the voiced 30 s after the noise are in.
        let s = WindowPlan.settled(audio, trim: SpeechTrimmer.Parameters())
        #expect(s.windows.count == plan.count - 1)
        #expect(s.windows.count >= 1)
    }

    /// Speech starting in the noise's second block, or in a later one; and a noise lead longer than the search.
    @Test(arguments: [25.0, 31.0, 59.5, 65.0, 95.0, 125.0, 200.0])
    func noiseLeadsOfAnyLengthKeepTheInvariant(lead: Double) throws {
        let audio = Self.roomNoise(lead) + Self.phrases([7, 8, 6, 9, 7, 5], lead: 0.1)
        let plan = try #require(Self.expectSettledMatchesFinal(audio, step: 48_000))
        if lead <= Double(WindowPlan.leadSearchBlocks) * 30 - 30 {
            #expect(plan[0].range.lowerBound >= Int((lead - 1) * Double(Self.rate)), "the noise lead is trimmed")
        }
    }

    /// No voice anywhere (whispering is unvoiced): nothing settles while recording, the final plan trims the
    /// lead on the whole recording, as the one-shot path does, and nothing is lost.
    @Test func noVoiceAnywhereSettlesNothingAndLosesNothing() throws {
        // Whisper-like: noise bursts (unvoiced) louder than the room noise, with pauses.
        var audio = Self.roomNoise(2, amplitude: 0.0005)
        for i in 0..<12 {
            audio += Self.roomNoise(5, amplitude: 0.03, seed: UInt32(100 + i)) + Self.roomNoise(0.5, amplitude: 0.0005, seed: 7)
        }
        let plan = try #require(Self.expectSettledMatchesFinal(audio, step: 48_000))
        #expect(WindowPlan.settled(audio, trim: SpeechTrimmer.Parameters()).windows.isEmpty)
        let full = SpeechTrimmer.speechRange(audio, parameters: SpeechTrimmer.Parameters()).range
        #expect(plan[0].range.lowerBound == full.lowerBound - full.lowerBound % WhisperAudio.hopLength)
    }

    @Test func withoutTrimmingThePlanStartsAtZeroAndRunsToTheEnd() throws {
        let audio = Self.long
        let plan = try #require(WindowPlan.final(audio, trim: nil))
        #expect(plan[0].range.lowerBound == 0)
        #expect(audio.count - plan.last!.range.upperBound < WhisperAudio.hopLength)
    }

    @Test func melInputIsTheOneShotPaddedAudioAroundTheWindow() throws {
        // The one-shot path computes the log-mel of reflect-pad(trimmed + 30 s of zeros); frame f covers
        // padded[f*160 ..< f*160 + 400]. A window's mel input must be exactly that span of padded samples.
        let audio = Self.long
        let trim = SpeechTrimmer.Parameters()
        let plan = try #require(WindowPlan.final(audio, trim: trim))
        let start = plan[0].range.lowerBound
        let end = SpeechTrimmer.speechRange(audio, parameters: trim).range.upperBound
        let padded = WhisperAudio.reflectPadded(Array(audio[start..<end]) + [Float](repeating: 0, count: WhisperAudio.nSamples),
                                                padding: WhisperAudio.nFFT / 2)
        for w in plan {
            let input = WindowPlan.melInput(audio, w)
            let from = w.range.lowerBound - start
            #expect(input.count == w.range.count + WhisperAudio.nFFT)
            #expect(input == Array(padded[from..<(from + input.count)]))
        }
    }

    @Test func fingerprintFollowsTheMelInput() throws {
        let audio = Self.long
        let plan = try #require(WindowPlan.final(audio, trim: SpeechTrimmer.Parameters()))
        let w = plan[1]
        var changed = audio
        changed[w.range.lowerBound + 1_000] += 0.001
        #expect(WindowPlan.fingerprint(audio, w) == WindowPlan.fingerprint(Array(audio), w))
        #expect(WindowPlan.fingerprint(audio, w) != WindowPlan.fingerprint(changed, w))
        // A change just past the window's end is inside its right context (the STFT sees it).
        var context = audio
        context[w.range.upperBound + 100] += 0.001
        #expect(WindowPlan.fingerprint(audio, w) != WindowPlan.fingerprint(context, w))
        // A change elsewhere does not touch it.
        var elsewhere = audio
        elsewhere[plan[3].range.lowerBound + 5_000] += 0.001
        #expect(WindowPlan.fingerprint(audio, w) == WindowPlan.fingerprint(elsewhere, w))
    }
}

private extension Array where Element == Float {
    func chunked(_ size: Int) -> [ArraySlice<Float>] {
        stride(from: 0, to: count, by: size).map { self[$0..<Swift.min($0 + size, count)] }
    }
}
