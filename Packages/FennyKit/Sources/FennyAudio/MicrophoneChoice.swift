import CoreAudio
import Foundation
import IOKit

/// Which microphone a dictation records from.
///
/// Left to itself the recorder follows the system input, and macOS hands that to a Bluetooth headset
/// the moment it connects: the headset drops into its call mode (music turns to mono), the first
/// second of speech is lost while it switches, and the audio system can stall for seconds. So by
/// default the Mac's own microphone is kept — pinned by id, which also keeps a headset that connects
/// in the middle of a recording from interrupting it.
public enum MicrophoneChoice {
    /// What the user asked for in Settings › «Микрофон».
    public enum Preference: Equatable, Sendable {
        /// The Mac's own microphone, whatever else is connected (the default).
        case mac
        /// Whatever macOS uses as the input — a Bluetooth headset as soon as it connects.
        case system
        /// One microphone picked by hand, by its CoreAudio UID.
        case device(uid: String)
    }

    public enum Source: String, Sendable {
        /// The microphone picked by hand in settings.
        case chosen
        /// The Mac's own microphone.
        case builtIn
        /// Whatever macOS uses as the input.
        case systemDefault
    }

    public struct Resolution: Equatable, Sendable {
        /// `nil` follows the system input.
        public var deviceID: AudioDeviceID?
        public var source: Source

        public init(deviceID: AudioDeviceID?, source: Source) {
            self.deviceID = deviceID
            self.source = source
        }
    }

    /// `.mac` (the default): the Mac's microphone when the system input is that microphone or a
    /// Bluetooth one. The system input is followed when the Mac has no microphone of its own, when
    /// the lid is closed (the built-in microphone is switched off then, even if still listed), and
    /// when the user chose something else in macOS (a USB microphone, a virtual device).
    /// `.system`: the system input, always. `.device`: that microphone while it is connected;
    /// while it is not, the same as `.mac` (headphones picked by hand and then put away).
    public static func resolve(_ preference: Preference, devices: [AudioInputDevice], lidClosed: Bool) -> Resolution {
        switch preference {
        case .system:
            return Resolution(deviceID: nil, source: .systemDefault)
        case .device(let uid):
            if let chosen = devices.first(where: { $0.uid == uid }) {
                return Resolution(deviceID: chosen.id, source: .chosen)
            }
        case .mac:
            break
        }
        let systemInput = devices.first(where: \.isDefault)
        let builtInOrHeadset = systemInput == nil || systemInput?.transport != .other
        if !lidClosed, builtInOrHeadset, let builtIn = devices.first(where: { $0.transport == .builtIn }) {
            return Resolution(deviceID: builtIn.id, source: .builtIn)
        }
        return Resolution(deviceID: nil, source: .systemDefault)
    }

    /// A microphone picked by hand that is not connected any more. The app then puts the setting back to
    /// the Mac's microphone (a hand-picked device is a choice for while it is there; «as in the system»
    /// is the one that follows headphones every time).
    public static func isMissing(_ preference: Preference, devices: [AudioInputDevice]) -> Bool {
        guard case .device(let uid) = preference else { return false }
        return !devices.contains { $0.uid == uid }
    }

    /// Whether the laptop lid is closed (always false on a desktop Mac).
    public static func isLidClosed() -> Bool {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        let value = IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue()
        return (value as? Bool) ?? false
    }
}

/// Calls `handler` on the main thread when a microphone appears or disappears or macOS switches
/// its input. Stops when released.
public final class AudioDeviceObserver: @unchecked Sendable {
    private static let selectors = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice]
    private let block: AudioObjectPropertyListenerBlock

    public init(_ handler: @escaping @MainActor @Sendable () -> Void) {
        block = { _, _ in MainActor.assumeIsolated { handler() } }
        for selector in Self.selectors {
            var address = Self.address(selector)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block)
        }
    }

    deinit {
        for selector in Self.selectors {
            var address = Self.address(selector)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block)
        }
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }
}
