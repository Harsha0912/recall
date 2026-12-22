# A switch for the microphone

**Settings > Calls & Sound** now has **Record Microphone**. It's on, as before. Without it, the only ways to stop the microphone were pausing everything or taking the permission away in System Settings.

- Turning it off keeps the sentence up to that moment, as turning Call Mode off does, and nothing after it, even if the microphone is slow to stop. Pause still drops the sentence.
- System sound, a running call and the screen don't stop. Notes that could only use the microphone aren't offered while it's off. If Recall sees a Zoom call before it's confirmed, it waits until the call is confirmed, then offers only if it can add Zoom's sound.
- The choice is one optional value, `microphone`, in `control.json`. It's written once someone uses the switch, or as `null` when the choice was lost and only the video choice has been made again. Nothing changes for everyone else.
- It follows **Save Screen Video** when that file is in trouble. A new install starts with it on. If the file is lost after setup, the microphone stays off until someone chooses, and the menu says so. Choosing screen video doesn't answer for the microphone. If the file can't be read, Recall stays paused.
- A Recall version from before this switch doesn't know the value. It records the microphone whatever the switch says, and drops the value when it saves the file. A running newer Recall puts it back. If that happens while the newer Recall is closed, the microphone is on again the next time it opens.

See RecordingControlTests, AudioRecorderTests and AppControllerTests.
