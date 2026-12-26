import AVFoundation
import CoreAudio
import FennyCore

/// Microphone capture → 16 kHz mono Float32, through a HAL input unit bound to one device by id
/// (`CaptureEngine`, `HALInputUnit`). No AVAudioEngine and no default-device aggregate on the normal
/// path: a recording from the pinned microphone is not touched by other devices appearing,
/// disappearing or becoming the system default (Bluetooth headphones connecting). Only when the
/// direct unit fails with an error at the start of a dictation is that dictation recorded through
/// the old AVAudioEngine path (`EngineInputUnit`); `captureSummary` and the log say which was used.
///
/// The main thread never waits on audio hardware: `start()` installs the recording and returns at
/// once (`isRecording` is true immediately); binding and starting the unit happen on the engine's
/// queue, and the first frames land in the recording as soon as the device delivers them. `stop()`
/// takes what was captured right away and leaves stopping the unit to that queue.
///
/// `prepare()` binds and initializes the unit ahead of time (no capture, no orange microphone
/// indicator) so a dictation only has to start it. With `keepEngineWarm` the unit is only stopped
/// between dictations (the indicator goes off), not torn down. No microphone permission is needed
/// until the unit actually starts.
@MainActor
public final class AudioRecorder: AudioRecording, AudioSnapshotting {
    public struct Configuration: Sendable {
        /// Hard cap on one dictation; samples beyond it are dropped and `onLimitReached` fires once.
        public var maxDuration: TimeInterval = 120
        public var levelUpdateInterval: TimeInterval = 1.0 / 30
        /// `nil` follows the system default input.
        public var inputDeviceID: AudioDeviceID?
        public var keepEngineWarm = true
        public init(maxDuration: TimeInterval = 120, levelUpdateInterval: TimeInterval = 1.0 / 30,
                    inputDeviceID: AudioDeviceID? = nil, keepEngineWarm: Bool = true) {
            self.maxDuration = maxDuration
            self.levelUpdateInterval = levelUpdateInterval
            self.inputDeviceID = inputDeviceID
            self.keepEngineWarm = keepEngineWarm
        }
    }

    public enum RecorderError: Error, LocalizedError, Sendable {
        case alreadyRecording
        case noInputDevice
        case engineStartFailed(String)
        case deviceSelectionFailed(String)
        /// The microphone delivers a sample format the resampler can't convert.
        case unsupportedInputFormat(sampleRate: Double, channels: Int)

        public var errorDescription: String? {
            switch self {
            case .alreadyRecording: "Запись уже идёт."
            case .noInputDevice: "Микрофон не найден."
            case .engineStartFailed(let why): "Не удалось запустить захват звука: \(why)"
            case .deviceSelectionFailed(let why): "Не удалось выбрать микрофон: \(why)"
            case .unsupportedInputFormat(let rate, let channels):
                "Этот микрофон не поддерживается (\(Int(rate)) Гц, каналов: \(channels)). Выберите другой в настройках."
            }
        }
    }

    public var onLevel: ((Float) -> Void)?
    /// With each level tick: `SpectrumAnalysis.bandCount` band levels 0...1 (low → high) of the latest ~32 ms,
    /// for the recording indicator. Computed only while this is set.
    public var onBands: (([Float]) -> Void)?
    /// Fires once per recording when `maxDuration` is hit; the controller should stop().
    public var onLimitReached: (() -> Void)?
    /// Capture moved to another device or format mid-recording (the microphone went away, the system
    /// input changed while following it). Recording continues automatically with what it had.
    public var onInputChanged: (() -> Void)?
    /// Nothing could be captured for the recording in progress (no input device, or it would not
    /// start for ~2 s). The recording stays open with no audio; the owner should end it and say so.
    public var onCaptureFailed: ((RecorderError) -> Void)?

    public private(set) var isRecording = false
    public private(set) var configuration: Configuration

    private let engine: CaptureEngine
    private var recording: CaptureRecording?
    private var levelTimer: Timer?
    private var limitReported = false

    public convenience init(configuration: Configuration = Configuration()) {
        self.init(configuration: configuration, hardware: HALCaptureHardware())
    }

    init(configuration: Configuration, hardware: CaptureHardware, timing: CaptureEngine.Timing = .init(),
         log: FennyLog = .shared) {
        self.configuration = configuration
        engine = CaptureEngine(hardware: hardware, pinned: configuration.inputDeviceID,
                               keepWarm: configuration.keepEngineWarm, timing: timing, log: log)
        engine.setEventHandler { [weak self] event in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.handle(event) } }
        }
    }

    /// Current recording length in seconds (16 kHz samples collected so far).
    public var duration: TimeInterval {
        Double(recording?.sink.sampleCount ?? 0) / FennyCore.AudioBuffer.sampleRate
    }

    /// `AudioSnapshotting`: the recording so far, for transcribing while recording (memory only).
    public var capturedSampleCount: Int { isRecording ? recording?.sink.sampleCount ?? 0 : 0 }
    public func snapshot() -> FennyCore.AudioBuffer { FennyCore.AudioBuffer(samples: recording?.sink.snapshot() ?? []) }

    /// The bound device's own input format (nil before `prepare()` has bound one, and after teardown).
    public var inputFormat: AVAudioFormat? {
        engine.currentFormat.flatMap { AVAudioFormat(standardFormatWithSampleRate: $0.sampleRate,
                                                     channels: AVAudioChannelCount($0.channels)) }
    }

    /// Which capture path dictations used since launch (direct HAL unit or the AVAudioEngine fallback),
    /// e.g. "direct 12, fallback 0, last direct" — for the problem report. No device names or ids.
    public var captureSummary: String { engine.pathSummary }

    /// The engine (tests: wait for its queue).
    var captureEngine: CaptureEngine { engine }

    // MARK: - Lifecycle

    /// Binds the unit ahead of time (on the capture queue) so the first `start()` is quick. Safe to call
    /// repeatedly. Never blocks on the device.
    public func prepare() throws {
        engine.prepare()
    }

    /// Begins a recording. Returns at once; the device is bound and started on the capture queue.
    public func start() throws {
        guard !isRecording else { throw RecorderError.alreadyRecording }
        let rec = CaptureRecording(maxDuration: configuration.maxDuration)
        recording = rec
        limitReported = false
        isRecording = true
        engine.begin(rec)
        startLevelTimer()
    }

    public func stop() -> FennyCore.AudioBuffer {
        FennyCore.AudioBuffer(samples: finishCapture())
    }

    public func cancel() {
        _ = finishCapture()
    }

    /// Switches the input device (`nil`: follow the system input). Takes effect on the next `start()`
    /// (a recording in progress is cancelled). A prepared unit is rebound for the new device in the
    /// background; before the first `prepare()` the choice only waits for it.
    public func selectInputDevice(_ id: AudioDeviceID?) throws {
        configuration.inputDeviceID = id
        if isRecording { cancel() }
        engine.setPinned(id)
    }

    /// Releases the unit entirely (e.g. when the app goes idle for a long time).
    public func teardownEngine() {
        if isRecording { cancel() }
        engine.teardown()
    }

    // MARK: - Internals

    private func finishCapture() -> [Float] {
        stopLevelTimer()
        isRecording = false
        guard let rec = recording else { return [] }
        recording = nil
        let samples = rec.finish()
        engine.end(rec)
        return samples
    }

    private func handle(_ event: CaptureEngine.Event) {
        switch event {
        case .inputChanged(let rec):
            guard rec === recording else { return }
            onInputChanged?()
        case .failed(let rec, let error):
            guard rec === recording else { return }
            onCaptureFailed?(error)
        }
    }

    private func startLevelTimer() {
        stopLevelTimer()
        let timer = Timer(timeInterval: configuration.levelUpdateInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.levelTick() }
        }
        timer.tolerance = configuration.levelUpdateInterval / 4
        RunLoop.main.add(timer, forMode: .common)
        levelTimer = timer
    }

    private func stopLevelTimer() {
        levelTimer?.invalidate()
        levelTimer = nil
    }

    private func levelTick() {
        guard isRecording, let sink = recording?.sink else { return }
        onLevel?(sink.level)
        if let onBands { onBands(SpectrumAnalysis.bandLevels(sink.recentSamples(SpectrumAnalysis.size))) }
        if sink.hitLimit, !limitReported {
            limitReported = true
            onLimitReached?()
        }
    }
}
