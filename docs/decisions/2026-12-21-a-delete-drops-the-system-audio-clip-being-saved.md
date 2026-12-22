# A delete drops the system audio clip still being saved

This extends [A pause drops the microphone clip still being saved](2026-12-21-a-pause-drops-the-mic-clip-being-saved.md) to all system audio: manual Call Mode, sound recorded during a detected call, and the last clip saved as a call ends.

A pause already stopped those saves. None of them checked for `recall delete`. If the database was busy when the delete arrived, the save could still add its row afterwards. In Call Mode it could also leave a recovery note that brought the clip back.

`AudioSaveGate`, which was `MicSaveGate`, now guards every save, on top of the permission each kind of audio already had. `recall delete` rounds its time down to a whole second, so the gate counts that whole second as before the delete. A clip that started before an unanswered delete is refused, and so is one that was being saved when a pause or a delete arrived.

## The last clip of a call

A clip can be held back while a call ends and saved a moment later under the ending's own permission. It now remembers how many times audio had been discarded when it was made. If that has changed by the time it would be saved, it is dropped.

## A call that is still going

The recorder treats a delete as a cut, not an end. If the call is still approved, sound that starts after the delete can be recorded, and the end of that call is reported as incomplete, whether or not the recorder was holding sound at that moment.

The app goes further, and that has not changed. Once it hears of a delete it stops recording the call, does not start again for that call, and forgets its review. The recorder's rule matters in the moment before that, and in case the app ever lets a call continue.

## Turning on answers what was missed

The recorders are told of a change one after the other, so system audio can hear of a resume without having heard of the pause before it. Turning on therefore answers any request still open, and drops the audio heard before it, including audio still held for its privacy check. Otherwise the gate would refuse system audio until the next pause.

Turning Call Mode off, locking, sleeping and quitting treat a clip as before. How system audio is captured and filtered has not changed, and `finishMeetingAudio` and `endMeetingAudio` are still separate.

## Limits

The limits in the microphone note apply here too. A clip goes whole, so a delete also removes words spoken just after it if they are in the same clip. The microphone hears of a delete first. If it is busy saving, system audio waits for that attempt to end, usually up to five seconds, and new system audio from that wait is dropped too.

A call's last clip that was fully saved before a delete is removed by the delete itself. The recorder does not report on it again.

Tests use generated audio through the full recorder, not the app. `PauseDuringSaveTests.swift` covers the microphone and Call Mode. `MeetingEndTests.swift` covers calls.
