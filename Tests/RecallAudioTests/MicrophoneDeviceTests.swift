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

@Test func aDefaultChangeDuringRegistrationIsObservedBeforePinning() {
    var current = airPods.id
    var listening = false
    let selected = MicrophoneDevice.watchedBuiltIn(
        defaultInput: { current },
        availableInputs: { [airPods, builtIn, usb] },
        watch: {
            listening = true
            current = usb.id
            return true
        },
        unwatch: { listening = false }
    )
    #expect(selected == nil)
    #expect(!listening)
    #expect(current == usb.id)
}

@Test func failedListenerRegistrationLeavesTheEngineOnTheDefaultInput() {
    var attempts = 0
    let selected = MicrophoneDevice.watchedBuiltIn(
        defaultInput: { airPods.id },
        availableInputs: { [airPods, builtIn] },
        watch: {
            attempts += 1
            return false
        },
        unwatch: { Issue.record("No listener was installed") }
    )
    #expect(attempts == 1)
    #expect(selected == nil)
}

@Test(arguments: [airPods, lowEnergy])
func aWatchedBluetoothInputUsesTheBuiltInMicrophone(current: MicrophoneDevice) {
    var listening = false
    let selected = MicrophoneDevice.watchedBuiltIn(
        defaultInput: { listening ? current.id : airPods.id },
        availableInputs: { [airPods, lowEnergy, builtIn] },
        watch: {
            listening = true
            return true
        },
        unwatch: { listening = false }
    )
    #expect(selected == builtIn.id)
    #expect(listening)
}
