import Foundation
import Testing
import FennyCore
@testable import FennyAudio

private func sine(frequency: Double, amplitude: Float, seconds: Double, sampleRate: Double = 16_000) -> [Float] {
    let n = Int(seconds * sampleRate)
    return (0..<n).map { amplitude * Float(sin(2 * .pi * frequency * Double($0) / sampleRate)) }
}

@Suite struct AudioAnalysisTests {
    @Test func rmsBasics() {
        #expect(AudioAnalysis.rms([Float]()) == 0)
        #expect(AudioAnalysis.rms([0, 0, 0]) == 0)
        #expect(AudioAnalysis.rms([0.5, -0.5, 0.5, -0.5]) == 0.5)
        let s = AudioAnalysis.rms(sine(frequency: 440, amplitude: 1, seconds: 1))
        #expect(abs(s - 0.7071) < 0.005)
    }

    @Test func decibelsAndNormalization() {
        #expect(AudioAnalysis.decibels(rms: 1) == 0)
        #expect(AudioAnalysis.decibels(rms: 0) == -160)
        #expect(AudioAnalysis.normalizedLevel(rms: 0) == 0)
        #expect(AudioAnalysis.normalizedLevel(rms: 1) == 1)
        #expect(AudioAnalysis.normalizedLevel(rms: 2) == 1, "clamped above full scale")
        #expect(AudioAnalysis.normalizedLevel(rms: 0.001) == 0, "-60 dB is the floor")
        let half = AudioAnalysis.normalizedLevel(rms: pow(10, -30 / 20)) // -30 dB
        #expect(abs(half - 0.5) < 0.01)
        let quiet = AudioAnalysis.normalizedLevel(rms: 0.0001)
        #expect(quiet == 0)
    }

    @Test func peakRMSFindsLoudestFrame() {
        var samples = [Float](repeating: 0, count: 1_600)
        samples += sine(frequency: 440, amplitude: 0.4, seconds: 0.1)
        samples += [Float](repeating: 0, count: 1_600)
        let peak = AudioAnalysis.peakRMS(samples, frameSize: 160)
        #expect(abs(peak - 0.4 * 0.7071) < 0.02)
        #expect(AudioAnalysis.peakRMS([], frameSize: 160) == 0)
    }

    @Test func trimSilenceKeepsSpeechWithPadding() {
        let lead = [Float](repeating: 0, count: 8_000)
        let tone = sine(frequency: 300, amplitude: 0.3, seconds: 0.2)
        let tail = [Float](repeating: 0, count: 8_000)
        let trimmed = AudioAnalysis.trimSilence(lead + tone + tail, thresholdDB: -45, frameSize: 160, padding: 160)
        #expect(trimmed.count == tone.count + 320)
        #expect(trimmed[0] == 0, "padding is silence from before the tone")
        #expect(trimmed[160] == tone[0])
    }

    @Test func trimSilenceEdgeCases() {
        #expect(AudioAnalysis.trimSilence([]) == [])
        #expect(AudioAnalysis.trimSilence([Float](repeating: 0, count: 16_000)) == [])
        let tone = sine(frequency: 300, amplitude: 0.3, seconds: 0.1)
        #expect(AudioAnalysis.trimSilence(tone, padding: 1_600) == tone, "padding is clamped to the buffer")
        // Below threshold everywhere → treated as silence.
        let whisper = sine(frequency: 300, amplitude: 0.001, seconds: 0.1)
        #expect(AudioAnalysis.trimSilence(whisper, thresholdDB: -45) == [])
    }

    @Test func audioBufferHelpers() {
        let lead = [Float](repeating: 0, count: 16_000)
        let tone = sine(frequency: 300, amplitude: 0.5, seconds: 0.5)
        let buffer = AudioBuffer(samples: lead + tone + lead)
        let trimmed = buffer.trimmingSilence(paddingSeconds: 0.1)
        #expect(trimmed.samples.count == tone.count + 3_200)
        #expect(abs(buffer.peakRMS - 0.5 * 0.7071) < 0.02)
    }
}
