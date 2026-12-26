# Record without a microphone

On a Mac without a microphone, Recall crashed when recording started, and again each time it opened. Mac mini, Mac Studio and Mac Pro have none built in. Seen on macOS 14.8.7 in a virtual Mac.

**Why:** without an input device, `AVAudioEngine` still reports a normal format for the app's side. Recall only checked that one. The device's own format was empty, so `installTap` raised an exception, and an exception from Objective-C ends a Swift app. `hasDevice()` didn't prevent it, because it was only asked to describe gaps in a call.

- Recall asks for a connected microphone before it opens the audio engine, then checks both formats. If one is connected but has no format yet, Recall tries again as after any other failed start.
- Without one, the microphone is "not connected". The screen and system sound are recorded as usual. The menu says **Recording • No Microphone**, and **Settings > Calls & Sound** says it too. It isn't shown as a failure or a missing permission.
- It looks again every 5 seconds without opening the audio engine, so a microphone connected later starts by itself.
- A device can still change between the check and the call. `SafeAudioEngine`, a small Objective-C part, asks for the input and its formats, adds the tap, starts and stops, and turns an exception into an error. Recall then tries again as after any other failed start. Swift can't catch these exceptions itself. The calls sit inside the Objective-C part, so an exception never passes through Swift code.
- Nothing is stored, so there is nothing to repair for someone whose Recall crashed before.

See SafeAudioEngineTests, MicrophoneDeviceTests and AudioRobustnessTests.
