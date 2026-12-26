import Testing
@testable import FennyWhisperMLX

/// With the vocabulary prompt Whisper reports a no-speech probability of 0 on noise and speech alike, so a
/// failed decode of loud noise (a fan, a car) used to come out as random words. The gate also asks the audio.
@Suite struct NoSpeechGateTests {
    private func isSilence(logprob: Float, noSpeech: Float = 0, threshold: Float? = 0.6, voice: Bool) -> Bool {
        NoSpeechGate.isSilence(avgLogprob: logprob, noSpeechProb: noSpeech, logprobThreshold: -1,
                               noSpeechThreshold: threshold, hasVoice: { voice })
    }

    @Test func aFailedDecodeOfAudioWithoutAVoiceIsSilence() {
        #expect(isSilence(logprob: -2.5, voice: false))
    }

    @Test func aFailedDecodeOfAudioWithAVoiceIsKept() {
        // Mumbled or far-away speech: unsure text is still the user's.
        #expect(!isSilence(logprob: -2.5, voice: true))
    }

    @Test func aConfidentDecodeIsKeptWhateverTheAudioCheckSays() {
        // Whispering has no voicing; a confident transcript of it must survive.
        #expect(!isSilence(logprob: -0.4, voice: false))
    }

    @Test func aConfidentDecodeDoesNotEvenRunTheAudioCheck() {
        var asked = false
        let silent = NoSpeechGate.isSilence(avgLogprob: -0.4, noSpeechProb: 0, logprobThreshold: -1, noSpeechThreshold: 0.6,
                                            hasVoice: { asked = true; return false })
        #expect(!silent)
        #expect(!asked)
    }

    private func confidentBudgetHit(tokens: Int, seconds: Double, voice: Bool) -> Bool {
        NoSpeechGate.isSilence(avgLogprob: -0.3, noSpeechProb: 0, logprobThreshold: -1, noSpeechThreshold: 0.6,
                               loop: .init(tokens: tokens, audioSeconds: seconds), hasVoice: { voice })
    }

    @Test func aConfidentLoopThatRanOutOfTokensOnAudioWithoutAVoiceIsSilence() {
        // Nothing said, the prompt echoed in a loop: 224 tokens from 5.9 s.
        #expect(confidentBudgetHit(tokens: 224, seconds: 5.9, voice: false))
    }

    @Test func aLoopOverRealSpeechIsKeptForTheLoopCollapser() {
        #expect(!confidentBudgetHit(tokens: 224, seconds: 5.9, voice: true))
    }

    @Test func aLongWindowThatFilledTheBudgetHonestlyIsKeptEvenWithoutVoicing() {
        // 30 s of dense (whispered) speech can reach 224 tokens: ≈ 7.5 tokens/s is speech, not a loop.
        #expect(!confidentBudgetHit(tokens: 224, seconds: 30, voice: false))
    }

    @Test func whispersOwnNoSpeechVerdictStillCounts() {
        #expect(isSilence(logprob: -2.5, noSpeech: 0.9, voice: true))
    }

    @Test func aDisabledGateNeverSaysSilence() {
        #expect(!isSilence(logprob: -2.5, noSpeech: 0.9, threshold: nil, voice: false))
    }
}
