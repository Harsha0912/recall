# A review says when any sound from the call was lost

A meeting review reported on the end of a call only. A clip of call sound that failed to save in the middle of the call disappeared, and the review could still say its coverage was complete.

## What counts as lost

- A clip of call sound that could not be saved, for any reason. These saves leave no recovery note, so a database that stays busy loses the clip.
- Sound dropped before it reached the recorder: a window change that no privacy check cleared, a check that ran late or timed out, a full holding buffer, or Recall playing a preview. This covers system audio only.
- A recording that had to start again during the call. What was said in between was never captured, and Recall cannot tell whether anyone spoke.
- A microphone clip that could not be saved and left no recovery note. This applies to Zoom notes too.
- Anything a pause drops, even after the call has ended: speech still in memory, a clip being saved, and saved clips of either kind that were waiting for transcription.
- A word shorter than a second just before a gap, which is too short to become a clip.

A microphone clip that is only waiting in a recovery note is not lost. It joins the review once it is recovered.

## What does not count

Dropped sound counts only if it was audible, using the same level and shortest length as the recorder's own check for speech. Silence dropped after a window change no longer makes a review incomplete. Before this, it did at the end of a call.

## How it works

`HeldSystemAudio` adds up the audible sound it drops. The final check of a call reads that total. Sound that arrives before the stream has finished starting is left out of it. `StreamRecorder` marks the call it belongs to when a clip is lost or recording has to start again. A lost microphone clip, and any clip a pause removes, is reported to `MeetingController` with its times, because by then no recorder knows which call it came from. The controller matches it to the call it overlaps, even if it arrives after the review.

Nothing about what is captured, filtered or saved has changed.

## Why the clip is not kept

Keeping it would need a recovery note, which `meeting-audio-storage.md` rules out for automatic sound. A pause does not remove notes that were already waiting. A note for call sound would need to be found and removed by a pause, a lock, Stop Meeting Notes or a withdrawn approval, including after a restart, when Recall no longer knows which notes came from a call.

## Limits

Gaps in microphone capture are not reported, such as a change of device or a preview playing. Only lost clips are.

A clip is matched to a call by its whole length, including up to a second before the speech and three seconds after it. A clip lost just outside a call can mark that call too.

Speech a pause drops from memory, and a short word before a gap, are judged by level only, so a noise can count as speech.

Microphone sound that has arrived but is still queued when a pause lands is dropped without a report. That is normally a fraction of a second. It can be a few seconds if the recorder is waiting on a busy database.

Only the latest review can still change. If another call has ended since, the earlier review keeps what it said.

Sound already cleared by a privacy check can be lost if the call ends in the instant before it reaches the recorder. That is not reported.

A click shorter than 0.15 seconds does not count, but many of them in one call add up.

Tests use generated audio and scripted signals. `MeetingEndTests.swift`, `LostSoundTests.swift` and `MeetingCoverageTests.swift` cover this.
