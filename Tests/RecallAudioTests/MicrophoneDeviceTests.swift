import CoreAudio
import Testing

@testable import RecallAudio

private let builtIn = UInt32(kAudioDeviceTransportTypeBuiltIn)
private let bluetooth = UInt32(kAudioDeviceTransportTypeBluetooth)
private let bluetoothLE = UInt32(kAudioDeviceTransportTypeBluetoothLE)
private let usb = UInt32(kAudioDeviceTransportTypeUSB)

private func device(_ id: AudioDeviceID, _ transport: UInt32, input: Bool = true)
    -> MicrophoneDevice
{
    MicrophoneDevice(id: id, transport: transport, hasInput: input)
}

@Test func bluetoothDefaultUsesTheBuiltInMicrophone() {
    let devices = [device(1, builtIn), device(2, bluetooth)]
    #expect(MicrophoneDevice.preferred(among: devices, defaultID: 2) == 1)
}

@Test func bluetoothLEDefaultUsesTheBuiltInMicrophone() {
    let devices = [device(1, builtIn), device(3, bluetoothLE)]
    #expect(MicrophoneDevice.preferred(among: devices, defaultID: 3) == 1)
}

@Test func builtInDefaultStaysTheDefault() {
    let devices = [device(1, builtIn), device(2, bluetooth)]
    #expect(MicrophoneDevice.preferred(among: devices, defaultID: 1) == 1)
}

@Test func usbDefaultStaysTheDefault() {
    let devices = [device(1, builtIn), device(2, bluetooth), device(4, usb)]
    #expect(MicrophoneDevice.preferred(among: devices, defaultID: 4) == 4)
}

@Test func bluetoothDefaultStaysWithoutABuiltInMicrophone() {
    let devices = [device(2, bluetooth), device(4, usb)]
    #expect(MicrophoneDevice.preferred(among: devices, defaultID: 2) == 2)
}

@Test func builtInDeviceWithoutInputIsNotAMicrophone() {
    let devices = [device(1, builtIn, input: false), device(2, bluetooth)]
    #expect(MicrophoneDevice.preferred(among: devices, defaultID: 2) == 2)
}

@Test func builtInSpeakersAreSkippedForTheBuiltInMicrophone() {
    let devices = [device(1, builtIn, input: false), device(5, builtIn), device(2, bluetooth)]
    #expect(MicrophoneDevice.preferred(among: devices, defaultID: 2) == 5)
}

@Test func unknownDefaultStaysTheDefault() {
    let devices = [device(1, builtIn), device(2, bluetooth)]
    #expect(MicrophoneDevice.preferred(among: devices, defaultID: 9) == 9)
}
