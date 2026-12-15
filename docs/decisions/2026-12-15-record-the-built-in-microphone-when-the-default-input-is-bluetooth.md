# Record the built-in microphone when the default input is Bluetooth

RECAL-149: with Recall recording, a press on the AirPods stem did not pause the music. macOS showed a notice that Recall's microphone cannot be controlled with AirPods, and playback did not change.

## Why it happened

`MicrophoneInput` opened `AVAudioEngine.inputNode`, which follows the default input. When AirPods connect, macOS usually makes them the default input, so Recall held the AirPods microphone all day. A Bluetooth headset with its microphone open runs in its call mode (HFP), not its music mode (A2DP). In call mode macOS 14 and later treat a stem press as "mute the microphone" for the app that records, not as play or pause. Recall does not take part in that gesture (`AVAudioApplication.setInputMuteStateChangeHandler`), so macOS showed the notice and nothing else happened.

Apple describes the gesture in WWDC23 session 10233, "Enhance your app's audio experience with AirPods", and in the documentation of `AVAudioApplication.setInputMuteStateChangeHandler(_:)`. Neither says in so many words that the gesture needs the headset's own microphone to be open. That part comes from reports by other developers, and the fix below still has to be checked on a real Mac with AirPods.

## What we chose

When the default input's transport type is Bluetooth or Bluetooth LE and the Mac has a built-in microphone, `MicrophoneInput` sets the built-in microphone as the engine's device (`kAudioOutputUnitProperty_CurrentDevice`) before it reads the format. `MicrophoneDevice.builtInInsteadOfBluetooth(defaultInput:inputs:)` in `Sources/RecallAudio/MicrophoneDevice.swift` makes the choice from plain values, so `Tests/RecallAudioTests/MicrophoneDeviceTests.swift` covers it without a device. Every other default input is used as before.

An engine with a set device no longer follows the default input, so while the built-in microphone is set, `MicrophoneInput` listens for `kAudioHardwarePropertyDefaultInputDevice` and reports "the audio device changed" like the engine's own notice. `StreamRecorder` then starts again a second later and chooses again.

After setting the device, the start fails with an error, and is retried, if the engine's format still has another sample rate than the device. A tap with the wrong sample rate raises an Objective-C exception, which would end the app.

Taking part in the mute gesture instead was not chosen. The stem press would then mute Recall, and the ticket asks for it to pause the music. Recording through the headset also keeps it in call mode, where music sounds worse.

## What it costs

- On a Mac with no built-in microphone (a Mac mini, a Mac Studio) nothing changes: Recall still records the headset, and the stem press still shows the notice.
- A MacBook with its lid closed may still list a built-in microphone that hears nothing. Then Recall records silence while AirPods are the default input. Nobody has checked this.
- On a call taken with AirPods, Recall hears your voice through the Mac's microphone, from farther away than the headset's.
- There is no setting to record the headset anyway.

## Where to look

- `Sources/RecallAudio/MicrophoneDevice.swift`
- `Sources/RecallAudio/MicrophoneInput.swift`
- `Tests/RecallAudioTests/MicrophoneDeviceTests.swift`
