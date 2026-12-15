# Record the built-in mic when the default input is Bluetooth

`MicrophoneInput` recorded from the system default input. With AirPods connected, that is usually the AirPods mic. On macOS 14 and later, pressing the AirPods stem while an app holds the AirPods mic mutes that app's input instead of pausing music, so macOS showed a microphone notice naming Recall and the music kept playing. Holding the AirPods mic open also keeps them in the low quality call profile, which makes music sound worse.

## What we chose

Before each start, `MicrophoneInput` reads the default input and the list of audio devices from CoreAudio. If the default input is Bluetooth or Bluetooth LE and the Mac has a built-in device with input streams, it records from that built-in mic by setting `kAudioOutputUnitProperty_CurrentDevice` on the input node's audio unit. Otherwise it keeps the default, so a USB mic or a Mac without a built-in mic works as before. Every start picks again, including the restart after `AVAudioEngineConfigurationChange`, so connecting AirPods mid-recording moves Recall to the built-in mic. The log line `mic device <transport>` says which kind of device was picked, without its name.

## What it costs

On a call through AirPods, Recall hears the room through the Mac's mic instead of the AirPods mic. Your own voice may be quieter and the room louder. System audio still records the other side. Someone who wants Recall to use a Bluetooth mic cannot choose it. A Mac with no built-in mic, such as a Mac mini, still records from the AirPods and still has the stem problem.

Nobody has checked this on a Mac with AirPods yet. A real run should confirm that a stem press pauses and resumes music with Recall recording, that no microphone notice names Recall, and that the log says `mic device built-in`.

## Where to look

- `Sources/RecallAudio/MicrophoneDevice.swift`
- `Sources/RecallAudio/MicrophoneDevice+CoreAudio.swift`
- `Sources/RecallAudio/MicrophoneInput.swift`
- `Tests/RecallAudioTests/MicrophoneDeviceTests.swift`
