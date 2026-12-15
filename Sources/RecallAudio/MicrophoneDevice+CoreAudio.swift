import CoreAudio

extension MicrophoneDevice {
    static func defaultInputID() -> AudioDeviceID? {
        var defaultInput = address(
            kAudioHardwarePropertyDefaultInputDevice,
            scope: kAudioObjectPropertyScopeGlobal
        )
        var id: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyData(system, &defaultInput, 0, nil, &size, &id) == noErr,
            id != 0
        else {
            return nil
        }
        return id
    }

    static func all() -> [MicrophoneDevice] {
        var devices = address(kAudioHardwarePropertyDevices, scope: kAudioObjectPropertyScopeGlobal)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &devices, 0, nil, &size) == noErr else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(system, &devices, 0, nil, &size, &ids) == noErr else {
            return []
        }
        return ids.prefix(Int(size) / MemoryLayout<AudioDeviceID>.size).map { id in
            MicrophoneDevice(id: id, transport: transport(of: id), hasInput: hasInput(id))
        }
    }

    private static func transport(of id: AudioDeviceID) -> UInt32 {
        var transport = address(
            kAudioDevicePropertyTransportType,
            scope: kAudioObjectPropertyScopeGlobal
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &transport, 0, nil, &size, &value) == noErr else {
            return 0
        }
        return value
    }

    private static func hasInput(_ id: AudioDeviceID) -> Bool {
        var streams = address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &size) == noErr && size > 0
    }

    private static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
    }
}
