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

@Test(arguments: [airPods, usb])
func aSwitchDuringEnumerationUsesTheNewDefault(initial: MicrophoneDevice) throws {
    let replacement = initial == usb ? airPods : usb
    var current = initial
    var listening = false
    var reads = 0
    let startup = MicrophoneDevice.startup(
        defaultInput: {
            #expect(listening)
            return current.id
        },
        availableInputs: {
            #expect(listening)
            let snapshot = [current, builtIn]
            current = replacement
            reads += 1
            return snapshot
        },
        watch: {
            listening = true
            return true
        }
    )
    let route = try #require(startup)
    #expect(reads == 2)
    #expect(route.observed == replacement.id)
    #expect(route.builtIn == (replacement == airPods ? builtIn.id : nil))
    #expect(listening)
    route.handOffToEngine(
        pinned: route.builtIn != nil,
        unwatch: { listening = false },
        current: { current.id },
        changed: { Issue.record("The route was already updated") }
    )
    #expect(listening == (replacement == airPods))
}

@Test func failedListenerRegistrationLeavesTheEngineOnTheDefaultInput() {
    var attempts = 0
    let startup = MicrophoneDevice.startup(
        defaultInput: {
            Issue.record("Discovery started without a listener")
            return airPods.id
        },
        availableInputs: { [airPods, builtIn] },
        watch: {
            attempts += 1
            return false
        }
    )
    #expect(attempts == 1)
    #expect(startup == nil)
}

@Test(arguments: [airPods, lowEnergy])
func aWatchedBluetoothInputUsesTheBuiltInMicrophone(current: MicrophoneDevice) {
    let startup = MicrophoneDevice.startup(
        defaultInput: { current.id },
        availableInputs: { [airPods, lowEnergy, builtIn] },
        watch: { true }
    )
    #expect(startup?.builtIn == builtIn.id)
}

@Test(arguments: [airPods, usb])
func aSwitchBeforeEngineOwnershipRequestsARestart(initial: MicrophoneDevice) throws {
    let startup = MicrophoneDevice.startup(
        defaultInput: { initial.id },
        availableInputs: { [usb, airPods, builtIn] },
        watch: { true }
    )
    let route = try #require(startup)
    var listening = true
    var changes = 0
    route.handOffToEngine(
        pinned: route.builtIn != nil,
        unwatch: { listening = false },
        current: { initial == usb ? airPods.id : usb.id },
        changed: { changes += 1 }
    )
    #expect(changes == 1)
    #expect(listening == (initial == airPods))
}

@Test func aDeviceLookupThatFailsCountsAsConnected() {
    func connected(_ devices: [AudioDeviceID]?, _ sizes: [AudioDeviceID: UInt32]) -> Bool {
        MicrophoneDevice.isAnyConnected(devices: { devices }, inputSize: { sizes[$0] })
    }
    #expect(connected(nil, [:]))
    #expect(!connected([], [:]))
    #expect(!connected([1, 2], [1: 0, 2: 0]))
    #expect(connected([1, 2], [1: 0, 2: 4]))
    #expect(connected([1, 2], [1: 0]))
}

@Test func theLevelFollowsTheMicrophoneThatWasOpened() throws {
    let route = try #require(
        MicrophoneDevice.startup(
            defaultInput: { airPods.id },
            availableInputs: { [airPods, builtIn] },
            watch: { true }
        )
    )
    #expect(route.opened(pinned: true) == builtIn.id)
    #expect(route.opened(pinned: false) == airPods.id)
}

@Test func onlyTheBuiltInMicrophoneDuringACallIsMadeLouder() {
    #expect(MicrophoneDevice.gain(transport: builtIn.transport, channels: 3) == 5)
    #expect(MicrophoneDevice.gain(transport: builtIn.transport, channels: 1) == 1)
    #expect(MicrophoneDevice.gain(transport: builtIn.transport, channels: 2) == 1)
    #expect(MicrophoneDevice.gain(transport: usb.transport, channels: 14) == 1)
    #expect(MicrophoneDevice.gain(transport: nil, channels: 3) == 1)
}

@Test(arguments: [(0.0, UInt32(0)), (0, 1), (48000, 0)])
func aDeviceWithoutARateOrChannelsHasNoSound(rate: Double, channels: UInt32) {
    #expect(!MicrophoneDevice.hasSound(rate: rate, channels: channels))
    #expect(MicrophoneDevice.hasSound(rate: 48000, channels: 1))
}

@Test func aMacWithoutAMicrophoneSaysSoInsteadOfOpeningOne() async {
    let input = MicrophoneInput(isAway: { false }, isAnyConnected: { false })

    await #expect {
        try await input.start(onSamples: { _ in }, onStop: { _ in })
    } throws: { error in
        guard case AudioInputError.noDevice("microphone") = error else { return false }
        return true
    }
    #expect(await !input.hasDevice())
}
