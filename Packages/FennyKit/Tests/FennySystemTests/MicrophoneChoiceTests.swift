import CoreAudio
import FennySystem
import Testing
@testable import FennyAudio

@Suite struct MicrophoneChoiceTests {
    private static let mac = AudioInputDevice(id: 10, uid: "mac", name: "Mac", isDefault: false, transport: .builtIn)
    private static let headset = AudioInputDevice(id: 20, uid: "headset", name: "Headset", isDefault: false, transport: .bluetooth)
    private static let usb = AudioInputDevice(id: 30, uid: "usb", name: "USB", isDefault: false, transport: .other)

    /// The given devices with `defaultDevice` marked as the system default input.
    private static func devices(_ all: [AudioInputDevice], default defaultDevice: AudioInputDevice?) -> [AudioInputDevice] {
        all.map { device in
            var device = device
            device.isDefault = device.id == defaultDevice?.id
            return device
        }
    }

    private static func resolve(_ all: [AudioInputDevice], default defaultDevice: AudioInputDevice?,
                                _ preference: MicrophoneChoice.Preference = .mac,
                                lidClosed: Bool = false) -> MicrophoneChoice.Resolution {
        MicrophoneChoice.resolve(preference, devices: devices(all, default: defaultDevice), lidClosed: lidClosed)
    }

    @Test func theMacMicrophoneIsKeptWhenAHeadsetBecomesTheSystemInput() {
        let resolution = Self.resolve([Self.mac, Self.headset], default: Self.headset)
        #expect(resolution == .init(deviceID: Self.mac.id, source: .builtIn))
    }

    @Test func theMacMicrophoneIsPinnedEvenWhileItIsTheSystemInput() {
        // Pinned, so a headset that connects later (and takes over the system input) changes nothing.
        let resolution = Self.resolve([Self.mac], default: Self.mac)
        #expect(resolution == .init(deviceID: Self.mac.id, source: .builtIn))
    }

    @Test func theSystemIsFollowedWhenTheMacHasNoMicrophone() {
        let resolution = Self.resolve([Self.headset], default: Self.headset)
        #expect(resolution == .init(deviceID: nil, source: .systemDefault))
    }

    @Test func theSystemIsFollowedWhenTheLidIsClosed() {
        // The built-in microphone is switched off under a closed lid, even if it is still listed.
        let resolution = Self.resolve([Self.mac, Self.headset], default: Self.headset, lidClosed: true)
        #expect(resolution == .init(deviceID: nil, source: .systemDefault))
    }

    @Test func aWiredMicrophoneChosenInTheSystemIsLeftAlone() {
        let resolution = Self.resolve([Self.mac, Self.usb], default: Self.usb)
        #expect(resolution == .init(deviceID: nil, source: .systemDefault))
    }

    @Test func asInTheSystemFollowsTheSystemInputEvenToAHeadset() {
        let resolution = Self.resolve([Self.mac, Self.headset], default: Self.headset, .system)
        #expect(resolution == .init(deviceID: nil, source: .systemDefault))
    }

    @Test func asInTheSystemDoesNotPinTheMacMicrophone() {
        let resolution = Self.resolve([Self.mac], default: Self.mac, .system)
        #expect(resolution == .init(deviceID: nil, source: .systemDefault))
    }

    @Test func aChosenMicrophoneIsUsedWhileItIsConnected() {
        let resolution = Self.resolve([Self.mac, Self.headset], default: Self.mac, .device(uid: "headset"))
        #expect(resolution == .init(deviceID: Self.headset.id, source: .chosen))
    }

    @Test func aChosenMicrophoneThatIsNotConnectedMeansTheMacMicrophone() {
        // Headphones picked by hand and then put away: dictation goes on with the Mac's microphone, no questions.
        let resolution = Self.resolve([Self.mac, Self.usb], default: Self.mac, .device(uid: "headset"))
        #expect(resolution == .init(deviceID: Self.mac.id, source: .builtIn))
    }

    @Test func onlyAPickedDeviceThatIsNotConnectedCountsAsMissing() {
        let connected = Self.devices([Self.mac, Self.headset], default: Self.mac)
        #expect(!MicrophoneChoice.isMissing(.device(uid: "headset"), devices: connected))
        #expect(MicrophoneChoice.isMissing(.device(uid: "headset"), devices: Self.devices([Self.mac], default: Self.mac)))
        #expect(!MicrophoneChoice.isMissing(.mac, devices: []))
        #expect(!MicrophoneChoice.isMissing(.system, devices: []))
    }

    @Test func noDevicesFollowsTheSystem() {
        let resolution = Self.resolve([], default: nil)
        #expect(resolution == .init(deviceID: nil, source: .systemDefault))
    }

    @Test @MainActor func settingTheMicrophoneBeforeTheFirstUseDoesNotBuildTheEngine() throws {
        // The unit is bound once the microphone is allowed; a choice made earlier only waits for it.
        let recorder = AudioRecorder(configuration: .init(maxDuration: 5), hardware: HALCaptureHardware(), log: testCaptureLog)
        try recorder.selectInputDevice(AudioInputDevices.defaultInputDeviceID())
        recorder.captureEngine.sync()
        #expect(recorder.inputFormat == nil)
        recorder.teardownEngine()
    }

    /// Records from the real microphone, so it runs only when asked for (`FENNY_HARDWARE_TESTS=1 swift test
    /// --filter aPinnedMicrophoneRecordsAgainAndAgain`) and where a microphone and the permission exist. Not part
    /// of the plain suite: it turns the real microphone on. More in `AudioCaptureHardwareTests`.
    private static var builtInMicrophone: AudioInputDevice? {
        guard ProcessInfo.processInfo.environment["FENNY_HARDWARE_TESTS"] == "1" else { return nil }
        guard Permissions.microphoneStatus() == .granted, !MicrophoneChoice.isLidClosed() else { return nil }
        return AudioInputDevices.list().first { $0.transport == .builtIn }
    }

    @Test(.enabled(if: builtInMicrophone != nil)) @MainActor
    func aPinnedMicrophoneRecordsAgainAndAgain() async throws {
        // The pinned device runs at its own sample rate, which is not always the system input's;
        // the unit must render in the device's format, or it records nothing.
        let recorder = AudioRecorder(configuration: .init(maxDuration: 5), hardware: HALCaptureHardware(), log: testCaptureLog)
        try recorder.prepare()
        try recorder.selectInputDevice(Self.builtInMicrophone?.id)
        for _ in 0..<2 {
            try recorder.start()
            try await Task.sleep(for: .milliseconds(400))
            #expect(recorder.stop().samples.count > 1_600)
        }
        recorder.teardownEngine()
    }
}
