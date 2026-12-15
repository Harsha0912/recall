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

    static func watchedBuiltIn(
        defaultInput: () -> AudioDeviceID? = {
            number(kAudioHardwarePropertyDefaultInputDevice, of: system)
        },
        availableInputs: () -> [MicrophoneDevice] = inputs,
        watch: () -> Bool,
        unwatch: () -> Void
    ) -> AudioDeviceID? {
        guard let original = defaultInput(),
            let device = builtInInsteadOfBluetooth(
                defaultInput: original,
                inputs: availableInputs()
            ),
            watch()
        else { return nil }
        let current = defaultInput()
        if current == original { return device }
        if let replacement = builtInInsteadOfBluetooth(
            defaultInput: current,
            inputs: availableInputs()
        ) {
            return replacement
        }
        unwatch()
        return nil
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

    private static func inputs() -> [MicrophoneDevice] {
        var devices = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &devices, 0, nil, &size) == noErr else {
            return []
        }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &devices, 0, nil, &size, &ids) == noErr else {
            return []
        }
        return ids.prefix(Int(size) / MemoryLayout<AudioDeviceID>.size).compactMap { id in
            guard hasInput(id), let transport = number(kAudioDevicePropertyTransportType, of: id)
            else { return nil }
            return MicrophoneDevice(id: id, transport: transport)
        }
    }

    private static func hasInput(_ device: AudioDeviceID) -> Bool {
        var streams = address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &size) == noErr && size > 0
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
