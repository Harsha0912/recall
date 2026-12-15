import CoreAudio

struct MicrophoneDevice {
    let id: AudioDeviceID
    let transport: UInt32
    let hasInput: Bool

    var isBluetooth: Bool {
        transport == UInt32(kAudioDeviceTransportTypeBluetooth)
            || transport == UInt32(kAudioDeviceTransportTypeBluetoothLE)
    }

    var isBuiltInMicrophone: Bool {
        transport == UInt32(kAudioDeviceTransportTypeBuiltIn) && hasInput
    }

    var transportName: String {
        switch transport {
        case UInt32(kAudioDeviceTransportTypeBuiltIn):
            "built-in"
        case UInt32(kAudioDeviceTransportTypeBluetooth):
            "bluetooth"
        case UInt32(kAudioDeviceTransportTypeBluetoothLE):
            "bluetooth LE"
        case UInt32(kAudioDeviceTransportTypeUSB):
            "USB"
        default:
            "other"
        }
    }

    static func preferred(among devices: [MicrophoneDevice], defaultID: AudioDeviceID)
        -> AudioDeviceID
    {
        guard let current = devices.first(where: { $0.id == defaultID }), current.isBluetooth,
            let builtIn = devices.first(where: { $0.isBuiltInMicrophone })
        else {
            return defaultID
        }
        return builtIn.id
    }
}
