import CoreAudio
import Foundation
import os
import FennyCore

/// Owns the input unit and every call into the audio hardware. All of it runs on one serial queue, so
/// the main thread (and the dictation key's event tap on it) never waits on a device — a Bluetooth
/// headset can take seconds to start or stop. Callers only enqueue work; the samples flow through the
/// `CaptureRecording` they hand in, which the main thread can finish at any moment.
///
/// Device events (logged by kind and format only, never a device name or id):
/// - pinned device (`pinned != nil`, normally the built-in microphone): other devices appearing,
///   disappearing or becoming the system default change nothing — the unit is bound to the device
///   itself, not to the system default, so capture goes on untouched. Only the pinned device dying
///   or changing its own format rebinds; when it is gone the recording continues on the system input.
/// - no pin: the system's default input at start, bound explicitly; when the default changes or the
///   device goes away, the unit is rebound to the new default and the recording continues.
/// - a device that is not usable yet (0 Hz while a headset switches profiles) or fails to start is
///   retried every 250 ms (1 s after the first 3 s) until the recording ends; what was recorded is kept.
/// - path: the direct HAL unit normally; if it fails with an error at the start of a recording
///   (configure or start), that recording goes through the AVAudioEngine unit instead (one log line
///   with the error code, transport kind and format). Never switched mid-recording.
final class CaptureEngine: @unchecked Sendable {
    enum Event: Sendable {
        /// Capture moved to another device or format mid-recording.
        case inputChanged(CaptureRecording)
        /// Nothing could be captured at all for this recording.
        case failed(CaptureRecording, AudioRecorder.RecorderError)
    }

    private let hardware: CaptureHardware
    private let keepWarm: Bool
    let queue = DispatchQueue(label: "app.fenny.capture", qos: .userInitiated)
    private let handler = OSAllocatedUnfairLock<(@Sendable (Event) -> Void)?>(initialState: nil)
    private let boundFormat = OSAllocatedUnfairLock<CaptureFormat?>(initialState: nil)
    private let timing: Timing

    struct Timing: Sendable {
        var retryInterval: TimeInterval = 0.25
        var slowRetryInterval: TimeInterval = 1
        var fastRetryWindow: TimeInterval = 3
        /// Without any audio for this long after starting, the recording is reported as failed.
        var failAfter: TimeInterval = 2
        var stallCheckInterval: TimeInterval = 0.5
        var stallAfter: TimeInterval = 2
        var maxStallRestarts = 2
    }

    // Queue-confined state.
    private var pinned: AudioDeviceID?
    private var prepared = false
    private var unit: CaptureUnit?
    private var unitPath: CapturePath = .direct
    /// The path this recording started on (nil until it started).
    private var recordingPath: CapturePath?
    private var running = false
    private var recording: CaptureRecording?
    private var pinnedLost = false
    /// Device changes during this recording that did not concern it. CoreAudio reports dozens within
    /// milliseconds when a headset connects: the first is logged, the rest are counted and summed up at the end.
    private var ignoredChanges = 0
    private var systemObservation: CaptureObservation?
    private var deviceObservation: CaptureObservation?
    private var beganAt = DispatchTime.now()
    private var everStarted = false
    private var failureReported = false
    private var retryScheduled = false
    private var retryLogged = false
    private var stallTimer: DispatchSourceTimer?
    private var lastWritten = 0
    private var lastProgress = DispatchTime.now()
    private var sawFrames = false
    private var stallRestarts = 0

    private let log: FennyLog

    init(hardware: CaptureHardware, pinned: AudioDeviceID?, keepWarm: Bool, timing: Timing = Timing(),
         log: FennyLog = .shared) {
        self.hardware = hardware
        self.pinned = pinned
        self.keepWarm = keepWarm
        self.timing = timing
        self.log = log
    }

    func setEventHandler(_ handler: (@Sendable (Event) -> Void)?) {
        self.handler.withLock { $0 = handler }
    }

    struct PathStats: Sendable {
        var direct = 0
        var fallback = 0
        var last: CapturePath?
    }
    private let stats = OSAllocatedUnfairLock(initialState: PathStats())

    /// Which path recordings used since launch, for the problem report: "direct 12, fallback 0, last direct".
    var pathSummary: String {
        let s = stats.withLock { $0 }
        return "direct \(s.direct), fallback \(s.fallback), last \(s.last?.label ?? "none")"
    }

    /// The bound device's own format; nil before the first bind and after teardown.
    var currentFormat: CaptureFormat? { boundFormat.withLock { $0 } }

    // MARK: - Commands (any thread; nothing waits)

    /// The device to record from (`nil`: the system input). A prepared idle unit is rebound now.
    func setPinned(_ device: AudioDeviceID?) {
        queue.async { [self] in
            pinned = device
            guard recording == nil else { return }
            if let unit, unit.device != target() { disposeUnit() }
            if prepared, unit == nil { bindIdle() }
        }
    }

    /// Binds and initializes the unit without starting it (no microphone indicator), so the first
    /// recording only has to start it.
    func prepare() {
        queue.async { [self] in
            prepared = true
            if unit == nil, recording == nil { bindIdle() }
        }
    }

    func begin(_ rec: CaptureRecording) {
        queue.async { [self] in
            // Stopped before the queue got to it (a quick tap): never turn the microphone on for it.
            guard !rec.isClosed else { return }
            recording = rec
            recordingPath = nil
            pinnedLost = false
            ignoredChanges = 0
            beganAt = .now()
            everStarted = false
            failureReported = false
            retryLogged = false
            stallRestarts = 0
            systemObservation = hardware.observeSystem(queue: queue) { [weak self] change in self?.reevaluate(change) }
            bindAndStart(after: nil)
            startStallTimer()
        }
    }

    func end(_ rec: CaptureRecording) {
        queue.async { [self] in
            guard recording === rec else { return }
            recording = nil
            if ignoredChanges > 1 {
                log.info("Capture: \(ignoredChanges - 1) more device changes during this recording did not concern it")
            }
            ignoredChanges = 0
            stopStallTimer()
            systemObservation?.cancel()
            systemObservation = nil
            deviceObservation?.cancel()
            deviceObservation = nil
            if running {
                unit?.stop()
                running = false
            }
            // A cold unit next time when the pin was lost (the next start binds what is current) or
            // when this recording needed the fallback (the next one tries the direct unit again, so a
            // one-off error — say right after wake — does not keep every later dictation on it).
            if !keepWarm || pinnedLost || unitPath != .direct { disposeUnit() }
            pinnedLost = false
        }
    }

    func teardown() {
        queue.async { [self] in
            recording = nil
            stopStallTimer()
            systemObservation?.cancel()
            systemObservation = nil
            disposeUnit()
            prepared = false
            boundFormat.withLock { $0 = nil }
        }
    }

    /// Waits until everything enqueued so far has run (tests).
    func sync() { queue.sync {} }

    // MARK: - Queue internals

    private func target() -> AudioDeviceID? {
        let alive = pinned.map { hardware.isAlive($0) } ?? false
        return CaptureTarget.resolve(pinned: pinned, pinnedLost: pinnedLost, pinnedAlive: alive,
                                     defaultInput: hardware.defaultInputDevice())
    }

    private func modeLabel() -> String { pinned != nil && !pinnedLost ? "chosen microphone" : "system input" }

    private func bindIdle() {
        guard let device = target(), let format = hardware.format(of: device), format.isUsable else { return }
        do {
            unit = try hardware.makeUnit(device: device, format: format)
            unitPath = .direct
            boundFormat.withLock { $0 = format }
        } catch {
            // The first recording decides whether this device needs the fallback.
            log.error("Capture: preparing the input failed (\(CaptureErrorCode.code(for: error)))")
        }
    }

    private func disposeUnit() {
        deviceObservation?.cancel()
        deviceObservation = nil
        unit?.dispose()
        unit = nil
        running = false
    }

    /// Binds the current target (reusing the warm unit when it still fits) and starts it.
    /// `after` is what caused a rebind mid-recording (nil for the initial start).
    private func bindAndStart(after cause: CaptureChange?) {
        guard let rec = recording, !rec.isClosed else { return }
        if let pinned, !pinnedLost, !hardware.isAlive(pinned) {
            pinnedLost = true
            log.info("Capture: the chosen microphone is gone, following the system input")
        }
        guard let device = target() else {
            retry(rec, cause: cause, problem: "no input device", error: .noInputDevice, failNow: !everStarted)
            return
        }
        guard let format = hardware.format(of: device), format.isUsable else {
            let label = hardware.format(of: device)?.label ?? "unknown format"
            retry(rec, cause: cause, problem: "input not ready (\(label))", error: .noInputDevice)
            return
        }
        // The path: a recording's first start tries the direct unit and falls back to the engine-based
        // one when the direct unit fails with an error (not when the device is merely slow or not
        // ready). Rebinds later in the recording stay on the path it started with.
        let mayFallBack = recordingPath == nil
        let wanted = recordingPath ?? .direct
        let t0 = DispatchTime.now()
        var bound: CaptureUnit
        var path: CapturePath
        if let unit, unit.device == device, unit.deviceFormat == format, !running,
           mayFallBack || unitPath == wanted {
            bound = unit
            path = unitPath
            bound.ring.reset()
        } else {
            disposeUnit()
            do {
                (bound, path) = try makeUnit(device: device, format: format, path: wanted, mayFallBack: mayFallBack)
            } catch {
                let code = CaptureErrorCode.code(for: error)
                retry(rec, cause: cause, problem: "binding failed (\(code))", error: .engineStartFailed(code),
                      failNow: mayFallBack && !Self.isTransient(error))
                return
            }
            unit = bound
            unitPath = path
        }
        do {
            guard try start(bound, for: rec) else { return }
        } catch {
            disposeUnit()
            let code = CaptureErrorCode.code(for: error)
            guard mayFallBack, path == .direct else {
                retry(rec, cause: cause, problem: "start failed (\(code))", error: .engineStartFailed(code),
                      failNow: mayFallBack)
                return
            }
            logFallback(step: "start", code: code, device: device, format: format)
            do {
                bound = try hardware.makeFallbackUnit(device: device, format: format)
                path = .fallback(code)
                unit = bound
                unitPath = path
                guard try start(bound, for: rec) else { return }
            } catch {
                disposeUnit()
                let fallbackCode = CaptureErrorCode.code(for: error)
                retry(rec, cause: cause, problem: "start failed (\(code); fallback \(fallbackCode))",
                      error: .engineStartFailed(code), failNow: true)
                return
            }
        }
        if recordingPath == nil {
            recordingPath = path
            let started = path
            stats.withLock { stats in
                stats.last = started
                if started == .direct { stats.direct += 1 } else { stats.fallback += 1 }
            }
        }
        running = true
        everStarted = true
        retryLogged = false
        sawFrames = false
        lastWritten = bound.ring.counters.totalWritten
        lastProgress = .now()
        let startMs = Self.ms(since: t0)
        let kind = hardware.kind(of: device)
        if let cause {
            let kept = String(format: "%.1fs", Double(rec.sink.sampleCount) / FennyCore.AudioBuffer.sampleRate)
            log.info("Capture resumed after \(cause.rawValue): \(path.label), \(modeLabel()), \(kind) \(bound.format.label), kept \(kept), start \(startMs) ms")
            emit(.inputChanged(rec))
        } else {
            log.info("Capture started: \(path.label), \(modeLabel()), \(kind) \(bound.format.label), start \(startMs) ms")
        }
    }

    /// Attaches the unit's ring to the recording, watches its device and starts it. False when the
    /// recording already ended (the unit is then left stopped).
    private func start(_ bound: CaptureUnit, for rec: CaptureRecording) throws -> Bool {
        let format = bound.format
        do {
            guard try rec.attach(ring: bound.ring, format: format) else { return false }
        } catch {
            throw AudioRecorder.RecorderError.unsupportedInputFormat(sampleRate: format.sampleRate, channels: format.channels)
        }
        boundFormat.withLock { $0 = bound.deviceFormat }
        deviceObservation?.cancel()
        deviceObservation = hardware.observe(device: bound.device, queue: queue) { [weak self] change in self?.reevaluate(change) }
        try bound.start()
        return true
    }

    private func makeUnit(device: AudioDeviceID, format: CaptureFormat, path wanted: CapturePath,
                          mayFallBack: Bool) throws -> (CaptureUnit, CapturePath) {
        if case .fallback = wanted { return (try hardware.makeFallbackUnit(device: device, format: format), wanted) }
        do {
            return (try hardware.makeUnit(device: device, format: format), .direct)
        } catch {
            guard mayFallBack, !Self.isTransient(error) else { throw error }
            let code = CaptureErrorCode.code(for: error)
            logFallback(step: "configure", code: code, device: device, format: format)
            return (try hardware.makeFallbackUnit(device: device, format: format), .fallback(code))
        }
    }

    /// One line per fallback: the error code, the device's transport kind and format (never its name or id).
    private func logFallback(step: String, code: String, device: AudioDeviceID, format: CaptureFormat) {
        log.error("Capture: direct input failed at \(step) (\(code)) on \(hardware.kind(of: device)) \(format.label) — this dictation uses the fallback")
    }

    /// The device is reconfiguring (its format moved under the unit): retried, not a reason to fall back.
    private static func isTransient(_ error: Error) -> Bool {
        if case HALInputUnit.UnitError.formatMismatch = error { return true }
        return false
    }

    /// Something about the devices changed. Rebinds only when the device to record from is no longer
    /// the bound one, or the bound one changed its format — anything else is logged and ignored.
    private func reevaluate(_ change: CaptureChange) {
        guard let rec = recording, !rec.isClosed else { return }
        if let pinned, !pinnedLost, !hardware.isAlive(pinned) {
            pinnedLost = true
            log.info("Capture: the chosen microphone is gone, following the system input")
        }
        let device = target()
        if running, let unit, unit.device == device, change != .stall {
            if hardware.format(of: unit.device) == unit.deviceFormat {
                if change != .retry {
                    ignoredChanges += 1
                    if ignoredChanges == 1 {
                        log.info("Capture: \(change.rawValue); capture stays on the \(modeLabel()) (\(unit.deviceFormat.label))")
                    }
                }
                return
            }
        }
        if !running, change != .retry, retryScheduled { return } // the pending retry rebinds
        let kept = String(format: "%.1fs", Double(rec.sink.sampleCount) / FennyCore.AudioBuffer.sampleRate)
        if running {
            log.info("Capture: \(change.rawValue) — rebinding the \(modeLabel()), kept \(kept)")
        }
        disposeUnit()
        bindAndStart(after: change)
    }

    private func retry(_ rec: CaptureRecording, cause: CaptureChange?, problem: String,
                       error: AudioRecorder.RecorderError, failNow: Bool = false) {
        if !retryLogged {
            retryLogged = true
            let kept = String(format: "%.1fs", Double(rec.sink.sampleCount) / FennyCore.AudioBuffer.sampleRate)
            log.error("Capture: \(problem)\(cause.map { " after \($0.rawValue)" } ?? ""), kept \(kept) — retrying")
        }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - beganAt.uptimeNanoseconds) / 1e9
        if !failureReported, !everStarted, rec.sink.sampleCount == 0, failNow || elapsed >= timing.failAfter {
            failureReported = true
            log.error("Capture: nothing could be recorded (\(ErrorCode.code(for: error)))")
            emit(.failed(rec, error))
        }
        guard !retryScheduled else { return }
        retryScheduled = true
        let interval = elapsed < timing.fastRetryWindow ? timing.retryInterval : timing.slowRetryInterval
        queue.asyncAfter(deadline: .now() + interval) { [weak self, weak rec] in
            guard let self else { return }
            self.retryScheduled = false
            guard let rec, self.recording === rec, !self.running else { return }
            self.reevaluate(.retry)
        }
    }

    private func emit(_ event: Event) {
        handler.withLock { $0 }?(event)
    }

    // MARK: - Stall watchdog

    /// A unit that delivered audio and then went quiet for `stallAfter` is restarted (at most
    /// `maxStallRestarts` times per recording). A unit that never delivered (a headset still
    /// negotiating) is left alone — restarting it would only start the negotiation over.
    private func startStallTimer() {
        stopStallTimer()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let ms = Int(timing.stallCheckInterval * 1_000)
        timer.schedule(deadline: .now() + .milliseconds(ms), repeating: .milliseconds(ms))
        timer.setEventHandler { [weak self] in self?.checkStall() }
        stallTimer = timer
        timer.resume()
    }

    private func stopStallTimer() {
        stallTimer?.cancel()
        stallTimer = nil
    }

    private func checkStall() {
        guard running, let unit, recording != nil else { return }
        let written = unit.ring.counters.totalWritten
        if written != lastWritten {
            lastWritten = written
            lastProgress = .now()
            sawFrames = true
            return
        }
        let quiet = Double(DispatchTime.now().uptimeNanoseconds - lastProgress.uptimeNanoseconds) / 1e9
        guard sawFrames, quiet >= timing.stallAfter, stallRestarts < timing.maxStallRestarts else { return }
        stallRestarts += 1
        lastProgress = .now()
        reevaluate(.stall)
    }

    private static func ms(since start: DispatchTime) -> Int {
        Int((DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000)
    }
}
