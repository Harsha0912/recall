import CoreAudio

struct MicrophoneDevice: Equatable, Sendable {
    var id: AudioDeviceID
    var transport: UInt32

    static func builtInInsteadOfBluetooth(
        defaultInput: AudioDeviceID?,
        inputs: [MicrophoneDevice]
    ) -> AudioDeviceID? {
        guard let current = inputs.first(where: { $0.id == defaultInput }),
            current.transport == kAudioDeviceTransportTypeBluetooth
                || current.transport == kAudioDeviceTransportTypeBluetoothLE
        else { return nil }
        return inputs.first { $0.transport == kAudioDeviceTransportTypeBuiltIn }?.id
    }

    struct Startup {
        let observed: AudioDeviceID?
        let builtIn: AudioDeviceID?

        func opened(pinned: Bool) -> AudioDeviceID? {
            pinned ? builtIn : observed
        }

        func handOffToEngine(
            pinned: Bool,
            unwatch: () -> Void,
            current: () -> AudioDeviceID? = MicrophoneDevice.defaultInput,
            changed: () -> Void
        ) {
            if !pinned { unwatch() }
            if current() != observed { changed() }
        }
    }

    private static func defaultInput() -> AudioDeviceID? {
        number(kAudioHardwarePropertyDefaultInputDevice, of: system)
    }

    static func startup(
        defaultInput: () -> AudioDeviceID? = MicrophoneDevice.defaultInput,
        availableInputs: () -> [MicrophoneDevice] = inputs,
        watch: () -> Bool
    ) -> Startup? {
        guard watch() else { return nil }
        let original = defaultInput()
        var devices = availableInputs()
        let current = defaultInput()
        if current != original { devices = availableInputs() }
        return Startup(
            observed: current,
            builtIn: builtInInsteadOfBluetooth(defaultInput: current, inputs: devices)
        )
    }

    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    static func isAnyConnected(
        devices: () -> [AudioDeviceID]? = MicrophoneDevice.devices,
        inputSize: (AudioDeviceID) -> UInt32? = MicrophoneDevice.inputSize
    ) -> Bool {
        guard let devices = devices() else { return true }
        return devices.contains { inputSize($0) != 0 }
    }

    static let callGain: Float = 5

    static func gain(transport: UInt32?, channels: UInt32) -> Float {
        transport == kAudioDeviceTransportTypeBuiltIn && channels > 2 ? callGain : 1
    }

    static func transport(of device: AudioDeviceID) -> UInt32? {
        number(kAudioDevicePropertyTransportType, of: device)
    }

    static func hasSound(rate: Double, channels: UInt32) -> Bool {
        rate > 0 && channels > 0
    }

    private static func devices() -> [AudioDeviceID]? {
        var devices = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &devices, 0, nil, &size) == noErr else {
            return nil
        }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &devices, 0, nil, &size, &ids) == noErr else {
            return nil
        }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioDeviceID>.size))
    }

    private static func inputs() -> [MicrophoneDevice] {
        (devices() ?? []).compactMap { id in
            guard let size = inputSize(id), size > 0,
                let transport = number(kAudioDevicePropertyTransportType, of: id)
            else { return nil }
            return MicrophoneDevice(id: id, transport: transport)
        }
    }

    private static func inputSize(_ device: AudioDeviceID) -> UInt32? {
        var streams = address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        let status = AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &size)
        return status == noErr ? size : nil
    }

    private static func number(
        _ selector: AudioObjectPropertySelector,
        of object: AudioObjectID
    ) -> UInt32? {
        var property = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &property, 0, nil, &size, &value) == noErr else {
            return nil
        }
        return value
    }
}
