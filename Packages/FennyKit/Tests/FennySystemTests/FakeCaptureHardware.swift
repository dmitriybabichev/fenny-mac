import CoreAudio
import Foundation
import FennyCore
@testable import FennyAudio

/// Capture tests log here, not into the app's real log.
let testCaptureLog = FennyLog(directory: FileManager.default.temporaryDirectory.appending(path: "fenny-capture-tests"))

/// Audio hardware for the capture tests: devices whose life, format and default-ness the test sets,
/// and units that "deliver" audio only when the test says so.
final class FakeCaptureHardware: CaptureHardware, @unchecked Sendable {
    struct Device {
        var alive = true
        var format: CaptureFormat
        var kind = "builtIn"
    }

    private let lock = NSLock()
    private var devices: [AudioDeviceID: Device] = [:]
    private var defaultInput: AudioDeviceID?
    private var observers: [UUID: (DispatchQueue, AudioDeviceID?, @Sendable (CaptureChange) -> Void)] = [:]
    private(set) var units: [FakeCaptureUnit] = []
    /// When set, `start()` of every unit waits for it (a slow Bluetooth device).
    var startGate: DispatchSemaphore?
    var startDelay: TimeInterval = 0
    /// Where the direct unit fails, and whether the fallback fails too.
    enum Failure { case none, configure, start }
    var directFails = Failure.none
    var fallbackFails = Failure.none

    init(_ devices: [AudioDeviceID: Device], defaultInput: AudioDeviceID?) {
        self.devices = devices
        self.defaultInput = defaultInput
    }

    // MARK: Test controls

    func setDefault(_ id: AudioDeviceID?) {
        lock.withLock { defaultInput = id }
        notify(.defaultInput, device: nil)
    }

    func add(_ id: AudioDeviceID, _ device: Device, makeDefault: Bool = false) {
        lock.withLock {
            devices[id] = device
            if makeDefault { defaultInput = id }
        }
        notify(.devices, device: nil)
        if makeDefault { notify(.defaultInput, device: nil) }
    }

    func remove(_ id: AudioDeviceID, newDefault: AudioDeviceID?) {
        lock.withLock {
            devices[id]?.alive = false
            devices[id] = nil
            if defaultInput == id { defaultInput = newDefault }
        }
        notify(.boundDevice, device: id)
        notify(.devices, device: nil)
        notify(.defaultInput, device: nil)
    }

    func setFormat(_ id: AudioDeviceID, _ format: CaptureFormat) {
        lock.withLock { devices[id]?.format = format }
        notify(.boundDevice, device: id)
    }

    var allUnits: [FakeCaptureUnit] { lock.withLock { units } }
    var liveUnits: [FakeCaptureUnit] { allUnits.filter { $0.isRunning } }
    var observerCount: Int { lock.withLock { observers.count } }

    private func notify(_ change: CaptureChange, device: AudioDeviceID?) {
        let targets = lock.withLock { observers.values.filter { $0.1 == nil || $0.1 == device } }
        for (queue, _, handler) in targets { queue.async { handler(change) } }
    }

    // MARK: CaptureHardware

    func defaultInputDevice() -> AudioDeviceID? { lock.withLock { defaultInput } }
    func isAlive(_ device: AudioDeviceID) -> Bool { lock.withLock { devices[device]?.alive ?? false } }
    func format(of device: AudioDeviceID) -> CaptureFormat? { lock.withLock { devices[device]?.format } }
    func kind(of device: AudioDeviceID) -> String { lock.withLock { devices[device]?.kind ?? "unknown" } }

    func makeUnit(device: AudioDeviceID, format: CaptureFormat) throws -> CaptureUnit {
        if directFails == .configure { throw HALInputUnit.UnitError.status(step: "device", -10851) }
        guard isAlive(device) else { throw HALInputUnit.UnitError.status(step: "device", -1) }
        let unit = FakeCaptureUnit(device: device, format: format, hardware: self, isFallback: false,
                                   failStart: directFails == .start)
        lock.withLock { units.append(unit) }
        return unit
    }

    func makeFallbackUnit(device: AudioDeviceID, format: CaptureFormat) throws -> CaptureUnit {
        if fallbackFails == .configure { throw EngineInputUnit.EngineError.deviceSelection }
        let unit = FakeCaptureUnit(device: device, format: format, hardware: self, isFallback: true,
                                   failStart: fallbackFails == .start)
        lock.withLock { units.append(unit) }
        return unit
    }

    func observeSystem(queue: DispatchQueue, _ handler: @escaping @Sendable (CaptureChange) -> Void) -> CaptureObservation {
        register(queue: queue, device: nil, handler)
    }

    func observe(device: AudioDeviceID, queue: DispatchQueue,
                 _ handler: @escaping @Sendable (CaptureChange) -> Void) -> CaptureObservation {
        register(queue: queue, device: device, handler)
    }

    private func register(queue: DispatchQueue, device: AudioDeviceID?,
                          _ handler: @escaping @Sendable (CaptureChange) -> Void) -> CaptureObservation {
        let id = UUID()
        lock.withLock { observers[id] = (queue, device, handler) }
        return FakeObservation { [weak self] in _ = self?.lock.withLock { self?.observers.removeValue(forKey: id) } }
    }
}

final class FakeObservation: CaptureObservation, @unchecked Sendable {
    private var onCancel: (() -> Void)?
    init(_ onCancel: @escaping () -> Void) { self.onCancel = onCancel }
    func cancel() { onCancel?(); onCancel = nil }
}

final class FakeCaptureUnit: CaptureUnit, @unchecked Sendable {
    let device: AudioDeviceID
    let format: CaptureFormat
    var deviceFormat: CaptureFormat { format }
    let ring: CaptureRing
    let isFallback: Bool
    private let failStart: Bool
    private weak var hardware: FakeCaptureHardware?
    private let lock = NSLock()
    private var running = false
    private(set) var starts = 0
    private(set) var stops = 0
    private(set) var disposed = false

    init(device: AudioDeviceID, format: CaptureFormat, hardware: FakeCaptureHardware, isFallback: Bool, failStart: Bool) {
        self.device = device
        self.format = format
        self.hardware = hardware
        self.isFallback = isFallback
        self.failStart = failStart
        ring = CaptureRing(capacity: Int(format.sampleRate * 4))
    }

    var isRunning: Bool { lock.withLock { running } }
    var startCount: Int { lock.withLock { starts } }
    var isDisposed: Bool { lock.withLock { disposed } }

    func start() throws {
        if failStart { throw HALInputUnit.UnitError.status(step: "start", -10875) }
        if let gate = hardware?.startGate { gate.wait(); gate.signal() }
        if let delay = hardware?.startDelay, delay > 0 { Thread.sleep(forTimeInterval: delay) }
        lock.withLock {
            precondition(!disposed, "started a disposed unit")
            running = true
            starts += 1
        }
    }

    func stop() { lock.withLock { if running { running = false; stops += 1 } } }
    func dispose() { lock.withLock { running = false; disposed = true } }

    /// The device delivers `frames` frames of `value` (only while running, as real hardware does).
    @discardableResult
    func deliver(_ frames: Int, value: Float = 0.25) -> Bool {
        guard isRunning else { return false }
        let buffer = [Float](repeating: value, count: frames)
        buffer.withUnsafeBufferPointer { ring.write($0.baseAddress!, count: frames) }
        return true
    }
}

extension CaptureFormat {
    static let mono16k = CaptureFormat(sampleRate: 16_000, channels: 1)
    static let mono48k = CaptureFormat(sampleRate: 48_000, channels: 1)
    static let headset24k = CaptureFormat(sampleRate: 24_000, channels: 1)
    static let notReady = CaptureFormat(sampleRate: 0, channels: 0)
}
