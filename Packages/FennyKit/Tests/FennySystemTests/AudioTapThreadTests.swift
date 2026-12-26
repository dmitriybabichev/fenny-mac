import AVFoundation
import Foundation
import Testing
@testable import FennyAudio

/// The input callback writes into the ring on the device's realtime thread and the consumer converts
/// on its own queue — neither is the main actor, and the recording collects it all.
@Test func audioFromAnotherThreadReachesTheRecording() async throws {
    let rec = CaptureRecording(maxDuration: 5)
    let ring = CaptureRing(capacity: 48_000)
    try rec.attach(ring: ring, format: .mono48k)
    let wroteOffMain: Bool = await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInteractive).async {
            let frames = [Float](repeating: 0.1, count: 480)
            for _ in 0..<10 { frames.withUnsafeBufferPointer { ring.write($0.baseAddress!, count: 480) } }
            continuation.resume(returning: !Thread.isMainThread)
        }
    }
    #expect(wroteOffMain)
    let samples = rec.finish()
    #expect(samples.count >= 1_500 && samples.count <= 1_700)
    // Closed: nothing more is taken in.
    let frames = [Float](repeating: 0.1, count: 480)
    frames.withUnsafeBufferPointer { ring.write($0.baseAddress!, count: 480) }
    #expect(rec.finish().isEmpty)
}

/// Transcribe while recording: a snapshot is the recording so far, and the recording goes on unchanged.
@Test func snapshotCopiesTheRecordingSoFarWithoutStoppingIt() throws {
    let sink = CaptureSink.holding((0..<1_000).map { Float($0) / 1_000 }, maxDuration: 5)
    let first = sink.snapshot()
    #expect(first.count == 1_000 && first[999] == 0.999)
    #expect(sink.sampleCount == 1_000)
    let buffer = AVAudioPCMBuffer(pcmFormat: AudioResampler.targetFormat, frameCapacity: 160)!
    buffer.frameLength = 160
    for i in 0..<160 { buffer.floatChannelData![0][i] = 0.5 }
    sink.append(buffer)
    #expect(first.count == 1_000, "the snapshot is a copy")
    let all = sink.drain()
    #expect(all.count == 1_160)
    #expect(Array(all.prefix(1_000)) == first)
}
