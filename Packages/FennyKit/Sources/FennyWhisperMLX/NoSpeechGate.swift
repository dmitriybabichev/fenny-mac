import Foundation

/// Decides that a decoded window is noise, not speech.
///
/// Whisper's own rule needs two signals: a failed decode (average log-probability under the threshold) and a
/// high no-speech probability. With the vocabulary prompt the second one is 0 on noise and on speech alike, so
/// 30 s of a loud fan or a car came out as random words. The audio itself is asked instead: a failed decode of
/// a window without a voice (`VoicingDetector`) is silence. A confident decode is never touched — whispering
/// has no voicing either — and the audio check runs only for failed decodes.
///
/// The exception is a decode that still ran out of tokens after the warmer retries, at a rate no speech
/// reaches: a loop, often a confident one, that on a quiet recording echoes the vocabulary prompt
/// («Jira, Microsoft.js, NestJS.T.JS.T.JS…»: 224 tokens from 5.9 s). Such a window without
/// a voice is silence too. A long dense window that fills the budget honestly (≈ 7 tokens/s) is not a loop,
/// so a whispered one is still kept.
enum NoSpeechGate {
    /// A window that ran out of tokens: how many it decoded and how long its audio is.
    struct BudgetLoop: Equatable {
        var tokens: Int
        var audioSeconds: Double
    }

    /// Tokens per second of audio above which a decode can't be speech (fast Russian ≈ 7–8; English less).
    static let impossibleTokenRate: Double = 15

    /// `noSpeechThreshold` nil switches the gate off. `loop`: set when the window hit the token budget.
    static func isSilence(avgLogprob: Float, noSpeechProb: Float, logprobThreshold: Float, noSpeechThreshold: Float?,
                          loop: BudgetLoop? = nil, hasVoice: () -> Bool) -> Bool {
        guard let noSpeechThreshold else { return false }
        guard avgLogprob < logprobThreshold else {
            guard let loop, Double(loop.tokens) > impossibleTokenRate * max(loop.audioSeconds, 0.1) else { return false }
            return !hasVoice()
        }
        return noSpeechProb > noSpeechThreshold || !hasVoice()
    }
}
