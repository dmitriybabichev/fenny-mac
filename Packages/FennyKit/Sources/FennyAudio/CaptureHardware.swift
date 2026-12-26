import AVFoundation
import CoreAudio

/// A device's own input stream format, as the HAL reports it.
struct CaptureFormat: Equatable, Sendable {
    var sampleRate: Double
    var channels: Int

    /// 0 Hz / 0 channels is what a device reports while it is still coming up (a Bluetooth headset
    /// switching profiles): not usable yet, to be retried shortly — never something to render in.
    var isUsable: Bool { sampleRate >= 8_000 && sampleRate <= 768_000 && channels > 0 && channels <= 64 }

    /// What the input unit hands to the consumer: the device's rate, mixed down to one channel.
    var monoFormat: AVAudioFormat? {
        guard isUsable else { return nil }
        return AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)
    }

    var label: String { "\(Int(sampleRate)) Hz \(channels) ch" }
}

/// What made the engine look at the devices again (logged by kind only).
enum CaptureChange: String, Sendable {
    /// A device appeared or disappeared.
    case devices = "device list changed"
    /// macOS switched its default input.
    case defaultInput = "system input changed"
    /// The bound device itself: died, or changed its rate or channels.
    case boundDevice = "microphone changed"
    case retry
    case stall = "capture stalled"
}

/// A bound, initialized input unit for one device. Created and driven on the engine's queue only;
/// its input callback writes into `ring` on the device's realtime thread.
protocol CaptureUnit: AnyObject, Sendable {
    var device: AudioDeviceID { get }
    /// The device's format as the HAL reported it when the unit was bound (for change detection).
    var deviceFormat: CaptureFormat { get }
    /// What the ring carries (mono at this rate). Equal to `deviceFormat` for the direct unit.
    var format: CaptureFormat { get }
    var ring: CaptureRing { get }
    /// Starts IO (the microphone indicator turns on). May take long on a slow device.
    func start() throws
    /// Stops IO; no input callback runs after it returns (the indicator turns off).
    func stop()
    /// Stops and releases the unit. Idempotent.
    func dispose()
}

protocol CaptureObservation: AnyObject, Sendable {
    func cancel()
}

/// The audio hardware as the capture engine sees it — the seam the tests replace with a fake.
/// Every call is made on the engine's serial queue.
protocol CaptureHardware: AnyObject, Sendable {
    func defaultInputDevice() -> AudioDeviceID?
    /// The device exists and is alive (not unplugged, not torn down).
    func isAlive(_ device: AudioDeviceID) -> Bool
    /// The device's input format (nominal rate, input channels); nil when it can't be read.
    func format(of device: AudioDeviceID) -> CaptureFormat?
    /// "builtIn" / "bluetooth" / "other": for the log only, never a name or an id.
    func kind(of device: AudioDeviceID) -> String
    /// The direct HAL input unit — the normal path.
    func makeUnit(device: AudioDeviceID, format: CaptureFormat) throws -> CaptureUnit
    /// The AVAudioEngine-based unit, used for a recording only when the direct unit could not be
    /// configured or started for the device (unusual hardware).
    func makeFallbackUnit(device: AudioDeviceID, format: CaptureFormat) throws -> CaptureUnit
    /// Device list and default input changes, delivered on `queue`.
    func observeSystem(queue: DispatchQueue, _ handler: @escaping @Sendable (CaptureChange) -> Void) -> CaptureObservation
    /// The device dying or changing its rate / input channels, delivered on `queue`.
    func observe(device: AudioDeviceID, queue: DispatchQueue,
                 _ handler: @escaping @Sendable (CaptureChange) -> Void) -> CaptureObservation
}

/// Which implementation a recording captures through.
enum CapturePath: Equatable, Sendable {
    case direct
    /// The direct unit failed with this error code; the engine-based unit was used instead.
    case fallback(String)

    var label: String {
        switch self {
        case .direct: "direct"
        case .fallback(let code): "fallback (\(code))"
        }
    }
}

/// Which device to capture from.
enum CaptureTarget {
    /// The pinned device while it is alive and was not lost during this recording (once lost, the
    /// recording stays on the system input even if it comes back, so a flapping USB microphone can't
    /// bounce it around); otherwise the system's current default input.
    static func resolve(pinned: AudioDeviceID?, pinnedLost: Bool, pinnedAlive: Bool,
                        defaultInput: AudioDeviceID?) -> AudioDeviceID? {
        if let pinned, !pinnedLost, pinnedAlive { return pinned }
        return defaultInput
    }
}
