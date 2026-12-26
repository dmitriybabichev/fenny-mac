import Testing
@testable import FennyCore

@Test func audioBufferDuration() {
    #expect(AudioBuffer(samples: Array(repeating: 0, count: 16_000)).duration == 1)
}
