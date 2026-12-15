import CoreAudio
import Testing

@testable import RecallAudio

private let builtIn = MicrophoneDevice(id: 1, transport: kAudioDeviceTransportTypeBuiltIn)
private let airPods = MicrophoneDevice(id: 2, transport: kAudioDeviceTransportTypeBluetooth)
private let lowEnergy = MicrophoneDevice(id: 3, transport: kAudioDeviceTransportTypeBluetoothLE)
private let usb = MicrophoneDevice(id: 4, transport: kAudioDeviceTransportTypeUSB)

@Test(arguments: [airPods, lowEnergy])
func aBluetoothDefaultInputIsReplacedByTheBuiltInMicrophone(bluetooth: MicrophoneDevice) {
    #expect(
        MicrophoneDevice.builtInInsteadOfBluetooth(
            defaultInput: bluetooth.id,
            inputs: [usb, bluetooth, builtIn]
        ) == builtIn.id
    )
}

@Test(arguments: [builtIn, usb])
func aDefaultInputThatIsNotBluetoothIsKept(device: MicrophoneDevice) {
    #expect(
        MicrophoneDevice.builtInInsteadOfBluetooth(
            defaultInput: device.id,
            inputs: [builtIn, airPods, usb]
        ) == nil
    )
}

@Test func aBluetoothDefaultInputIsKeptWhenTheMacHasNoBuiltInMicrophone() {
    #expect(
        MicrophoneDevice.builtInInsteadOfBluetooth(
            defaultInput: airPods.id,
            inputs: [airPods, usb]
        ) == nil
    )
}

@Test func anUnknownDefaultInputIsKept() {
    #expect(
        MicrophoneDevice.builtInInsteadOfBluetooth(defaultInput: nil, inputs: [builtIn, airPods])
            == nil
    )
}
