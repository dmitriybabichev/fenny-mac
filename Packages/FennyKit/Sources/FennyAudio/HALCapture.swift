import AudioToolbox
import CoreAudio
import Foundation

/// The real hardware: a HAL input unit (AUHAL, input enabled, output disabled) bound by id to one
/// device. No default-device aggregate and no output side are involved, so a device that appears,
/// disappears or becomes the system default (Bluetooth headphones connecting) does not touch it.
final class HALCaptureHardware: CaptureHardware, @unchecked Sendable {
    func defaultInputDevice() -> AudioDeviceID? { AudioInputDevices.defaultInputDeviceID() }

    func isAlive(_ device: AudioDeviceID) -> Bool {
        var alive: UInt32 = 0
        guard HAL.get(device, kAudioDevicePropertyDeviceIsAlive, &alive) else { return false }
        return alive != 0 && HAL.inputChannels(device) > 0
    }

    func format(of device: AudioDeviceID) -> CaptureFormat? {
        var rate: Float64 = 0
        guard HAL.get(device, kAudioDevicePropertyNominalSampleRate, &rate) else { return nil }
        return CaptureFormat(sampleRate: rate, channels: HAL.inputChannels(device))
    }

    func kind(of device: AudioDeviceID) -> String {
        var transport: UInt32 = 0
        guard HAL.get(device, kAudioDevicePropertyTransportType, &transport) else { return "unknown" }
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: return "builtIn"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "bluetooth"
        case kAudioDeviceTransportTypeUSB: return "usb"
        case kAudioDeviceTransportTypeVirtual: return "virtual"
        case kAudioDeviceTransportTypeAggregate: return "aggregate"
        default: return "other"
        }
    }

    func makeUnit(device: AudioDeviceID, format: CaptureFormat) throws -> CaptureUnit {
        try HALInputUnit(device: device, format: format)
    }

    func makeFallbackUnit(device: AudioDeviceID, format: CaptureFormat) throws -> CaptureUnit {
        try EngineInputUnit(device: device, deviceFormat: format)
    }

    func observeSystem(queue: DispatchQueue, _ handler: @escaping @Sendable (CaptureChange) -> Void) -> CaptureObservation {
        HALObservation(queue: queue, [
            (AudioObjectID(kAudioObjectSystemObject), HAL.address(kAudioHardwarePropertyDevices), .devices),
            (AudioObjectID(kAudioObjectSystemObject), HAL.address(kAudioHardwarePropertyDefaultInputDevice), .defaultInput),
        ], handler)
    }

    func observe(device: AudioDeviceID, queue: DispatchQueue,
                 _ handler: @escaping @Sendable (CaptureChange) -> Void) -> CaptureObservation {
        HALObservation(queue: queue, [
            (device, HAL.address(kAudioDevicePropertyDeviceIsAlive), .boundDevice),
            (device, HAL.address(kAudioDevicePropertyNominalSampleRate), .boundDevice),
            (device, HAL.address(kAudioDevicePropertyStreamConfiguration, scope: kAudioDevicePropertyScopeInput), .boundDevice),
        ], handler)
    }
}

/// Property listeners, removed on `cancel()` (or when released).
final class HALObservation: CaptureObservation, @unchecked Sendable {
    private let queue: DispatchQueue
    private var registrations: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private let lock = NSLock()

    init(queue: DispatchQueue, _ properties: [(AudioObjectID, AudioObjectPropertyAddress, CaptureChange)],
         _ handler: @escaping @Sendable (CaptureChange) -> Void) {
        self.queue = queue
        for (object, address, change) in properties {
            var address = address
            let block: AudioObjectPropertyListenerBlock = { _, _ in handler(change) }
            if AudioObjectAddPropertyListenerBlock(object, &address, queue, block) == noErr {
                registrations.append((object, address, block))
            }
        }
    }

    func cancel() {
        let current = lock.withLock {
            defer { registrations = [] }
            return registrations
        }
        for (object, address, block) in current {
            var address = address
            AudioObjectRemovePropertyListenerBlock(object, &address, queue, block)
        }
    }

    deinit { cancel() }
}

/// AUHAL bound to one input device, rendering the device's own format (its rate and channel count,
/// Float32 non-interleaved) into preallocated buffers on the realtime thread, mixed down to mono and
/// written into `ring`. The callback takes no lock but the ring's (one bounded memcpy), allocates
/// nothing and never touches Swift concurrency.
final class HALInputUnit: CaptureUnit, @unchecked Sendable {
    enum UnitError: Error {
        case componentMissing
        case status(step: String, OSStatus)
        /// The unit sees the device in another format than the device reports (it is reconfiguring).
        case formatMismatch
    }

    let device: AudioDeviceID
    let format: CaptureFormat
    var deviceFormat: CaptureFormat { format }
    let ring: CaptureRing

    private let unit: AudioUnit
    private let channels: Int
    private let capacityFrames: Int
    /// One preallocated Float32 buffer per device channel, and the list AudioUnitRender fills.
    private let channelData: UnsafeMutablePointer<UnsafeMutablePointer<Float>>
    private let bufferList: UnsafeMutableAudioBufferListPointer
    private let mono: UnsafeMutablePointer<Float>
    private let stateLock = NSLock()
    private var disposed = false

    init(device: AudioDeviceID, format: CaptureFormat) throws {
        guard format.isUsable else { throw UnitError.formatMismatch }
        var description = AudioComponentDescription(
            componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        guard let component = AudioComponentFindNext(nil, &description) else { throw UnitError.componentMissing }
        var instance: AudioUnit?
        try Self.check("new", AudioComponentInstanceNew(component, &instance))
        guard let unit = instance else { throw UnitError.componentMissing }

        func fail(_ error: Error) -> Error {
            AudioComponentInstanceDispose(unit)
            return error
        }
        do {
            var enable: UInt32 = 1
            var disable: UInt32 = 0
            // Input on element 1, output (element 0) off: this unit never touches an output device.
            try Self.check("enable input", AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO,
                                                                 kAudioUnitScope_Input, 1, &enable, 4))
            try Self.check("disable output", AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO,
                                                                   kAudioUnitScope_Output, 0, &disable, 4))
            var id = device
            try Self.check("device", AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                                           kAudioUnitScope_Global, 0, &id,
                                                           UInt32(MemoryLayout<AudioDeviceID>.size)))
            // The device side of element 1 is what the hardware delivers; render in exactly that.
            var deviceSide = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            try Self.check("device format", AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat,
                                                                  kAudioUnitScope_Input, 1, &deviceSide, &size))
            guard deviceSide.mSampleRate == format.sampleRate, Int(deviceSide.mChannelsPerFrame) == format.channels else {
                throw UnitError.formatMismatch
            }
            var client = AudioStreamBasicDescription(
                mSampleRate: format.sampleRate, mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
                mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
                mChannelsPerFrame: UInt32(format.channels), mBitsPerChannel: 32, mReserved: 0)
            try Self.check("client format", AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat,
                                                                  kAudioUnitScope_Output, 1, &client,
                                                                  UInt32(MemoryLayout<AudioStreamBasicDescription>.size)))
            var maxFrames: UInt32 = 0
            size = 4
            if AudioUnitGetProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0,
                                    &maxFrames, &size) != noErr { maxFrames = 0 }
            capacityFrames = max(Int(maxFrames), 8_192)
        } catch {
            throw fail(error)
        }

        self.device = device
        self.format = format
        self.unit = unit
        channels = format.channels
        ring = CaptureRing(capacity: max(Int(format.sampleRate * 4), 65_536))
        channelData = .allocate(capacity: channels)
        for c in 0..<channels {
            channelData[c] = .allocate(capacity: capacityFrames)
            channelData[c].initialize(repeating: 0, count: capacityFrames)
        }
        bufferList = AudioBufferList.allocate(maximumBuffers: channels)
        mono = .allocate(capacity: capacityFrames)
        mono.initialize(repeating: 0, count: capacityFrames)

        var callback = AURenderCallbackStruct(inputProc: halInputCallback,
                                              inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
        do {
            try Self.check("callback", AudioUnitSetProperty(unit, kAudioOutputUnitProperty_SetInputCallback,
                                                             kAudioUnitScope_Global, 0, &callback,
                                                             UInt32(MemoryLayout<AURenderCallbackStruct>.size)))
            try Self.check("initialize", AudioUnitInitialize(unit))
        } catch {
            dispose()
            throw error
        }
    }

    deinit {
        dispose()
        for c in 0..<channels { channelData[c].deallocate() }
        channelData.deallocate()
        free(bufferList.unsafeMutablePointer)
        mono.deallocate()
    }

    func start() throws {
        try Self.check("start", AudioOutputUnitStart(unit))
    }

    func stop() {
        stateLock.withLock {
            guard !disposed else { return }
            AudioOutputUnitStop(unit)
        }
    }

    func dispose() {
        stateLock.withLock {
            guard !disposed else { return }
            disposed = true
            AudioOutputUnitStop(unit)
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
        }
    }

    /// Realtime thread.
    fileprivate func render(_ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
                            _ timeStamp: UnsafePointer<AudioTimeStamp>, _ bus: UInt32, _ frames: UInt32) -> OSStatus {
        let n = Int(frames)
        guard n <= capacityFrames else {
            ring.noteDropped(n)
            return noErr
        }
        let bytes = UInt32(n * MemoryLayout<Float>.size)
        for c in 0..<channels {
            bufferList[c] = AudioBuffer(mNumberChannels: 1, mDataByteSize: bytes, mData: UnsafeMutableRawPointer(channelData[c]))
        }
        let status = AudioUnitRender(unit, flags, timeStamp, bus, frames, bufferList.unsafeMutablePointer)
        guard status == noErr else {
            ring.noteRenderError()
            return status
        }
        if channels == 1 {
            ring.write(channelData[0], count: n)
            return noErr
        }
        // Mixed down by averaging, so a microphone on any input of a multichannel device is heard.
        let scale = 1 / Float(channels)
        let first = channelData[0]
        for i in 0..<n { mono[i] = first[i] }
        for c in 1..<channels {
            let data = channelData[c]
            for i in 0..<n { mono[i] += data[i] }
        }
        for i in 0..<n { mono[i] *= scale }
        ring.write(mono, count: n)
        return noErr
    }

    private static func check(_ step: String, _ status: OSStatus) throws {
        guard status == noErr else { throw UnitError.status(step: step, status) }
    }
}

/// The C input callback: a plain function (no captures, no actor), forwarding to the unit.
private func halInputCallback(_ refCon: UnsafeMutableRawPointer,
                              _ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
                              _ timeStamp: UnsafePointer<AudioTimeStamp>,
                              _ bus: UInt32, _ frames: UInt32,
                              _ data: UnsafeMutablePointer<AudioBufferList>?) -> OSStatus {
    Unmanaged<HALInputUnit>.fromOpaque(refCon).takeUnretainedValue().render(flags, timeStamp, bus, frames)
}

/// Small CoreAudio property helpers.
enum HAL {
    static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func get<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: inout T,
                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> Bool {
        var address = address(selector, scope: scope)
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr
    }

    /// Input channels across the device's input streams (0 for an output-only or vanished device).
    static func inputChannels(_ device: AudioDeviceID) -> Int {
        var address = address(kAudioDevicePropertyStreamConfiguration, scope: kAudioDevicePropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}
