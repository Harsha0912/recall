# A review says when any sound from the call was lost

This extends [Save the last words when a detected call ends](2026-12-21-save-the-last-words-when-a-call-ends.md), which made a review report on the end of a call only. A clip of call sound that failed to save in the middle of the call disappeared, and the review could still say its coverage was complete.

## What counts as lost

- A clip of call sound that could not be saved, for any reason. These saves leave no recovery note, so a database that stays busy loses the clip.
- Sound dropped before it reached the recorder: a window change that no privacy check cleared, a check that ran late or timed out, a full holding buffer, or Recall playing a preview. This covers system audio only.
- A system audio recording that had to start again during the call. What was said in between was never captured, and Recall cannot tell whether anyone spoke.
- A silent system audio recording that Recall replaced during the call because an allowed app was playing. The sound from before the switch never arrived.
- A microphone clip that could not be saved and left no recovery note. This applies to Zoom notes too.
- Anything a pause drops, even after the call has ended: speech still in memory, a clip being saved, and clips of either kind from its last minute that had no words yet, also when they wait in a recovery note. If the pause cuts a clip, only the part it deletes counts. See [A pause deletes only the last minute](2026-12-22-a-pause-deletes-only-the-last-minute.md).
- Call sound from before or during a pause that arrives only after Resume.
- A word shorter than a second just before a gap, which is too short to become a clip.

A microphone clip that is only waiting in a recovery note is not counted as lost. Recall recovers the clip when it next starts, or in the cleanup it runs about every six hours while open. Its words return to the history only after the clip is then transcribed, which may not happen until Recall restarts, and reviews do not survive a restart. So a review can be missing those words without saying so. When notes use only the microphone, a last clip that had to wait like this can leave the review incomplete, because its words were not there when the call ended.

## With the other warnings

The review can also say that no sound from the browser was recorded, or that Zoom's sound came late or stopped partway. The browser warning is about who is missing and this one is about gaps, so both show when both apply. When Zoom's sound came late or stopped partway, that message replaces the general one, and it also says coverage is incomplete. A review with late sound always stays incomplete.

A report that the end was saved never clears a known loss, whether the end came from system audio or from the microphone.

## What does not count

Dropped sound counts only if it was audible, using the same level and shortest length as the recorder's own check for speech. Silence dropped after a window change no longer makes a review incomplete. Before this, it did at the end of a call.

## How it works

`HeldSystemAudio` adds up the audible sound it drops. The final check of a call reads that total. Sound that arrives before the stream has finished starting is left out of it. `StreamRecorder` marks the call it belongs to when a clip is lost or recording has to start again. A lost microphone clip, and any clip a pause removes, is reported to `MeetingController` with its times, because by then no recorder knows which call it came from. The controller matches it to the call it overlaps, even if it arrives after the review.

Nothing about what is captured, filtered or saved has changed.

## Why the clip is not kept

Keeping it would need a recovery note, which `2026-12-19-meeting-audio-storage.md` rules out for automatic sound. A pause removes only the waiting notes from the last minute. A note for call sound would need to be found and removed by a pause, a lock, Stop Meeting Notes or a withdrawn approval, including after a restart, when Recall no longer knows which notes came from a call.

## Limits

Gaps in microphone capture are reported too. See [A review says when the microphone stopped](2026-12-22-a-review-says-when-the-microphone-stopped.md).

A clip is matched to a call by its whole length, including up to a second before the speech and three seconds after it. A clip lost just outside a call can mark that call too.

A pause deletes the sound files of the clips it found first, and only then reads when they were recorded. While the database is busy, the review learns of them later. If the database can't be read at that moment, the clips are still deleted, but the review can say it is complete.

Speech a pause drops from memory, and a short word before a gap, are judged by level only, so a noise can count as speech.

Microphone sound that has arrived but is still queued when a pause lands is dropped without a report. That is normally a fraction of a second. It can be a few seconds if the recorder is waiting on a busy database.

Only the latest review can still change. If another call has ended since, the earlier review keeps what it said.

Sound already cleared by a privacy check can be lost if the call ends in the instant before it reaches the recorder. That is not reported.

A click shorter than 0.15 seconds does not count, but many of them in one call add up. At the very end of a call, even one click can count if it is still in memory.

If system audio stays silent while an allowed app plays, and a second recording does not help either, the review does not say so.

For the app's own sound, anything from before recording started is reported only if it started late or its start had to be tried again. See [A review says when a call's sound started late](2026-12-22-a-review-says-when-call-sound-started-late.md). Audio that cannot be converted to the recorder's format is not reported.

Tests use generated audio and scripted signals. `MeetingEndTests.swift`, `LostSoundTests.swift` and `MeetingCoverageTests.swift` cover this.
