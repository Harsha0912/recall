# A review says when any sound from the call was lost

A meeting review reported on the end of a call only. A clip of call sound that failed to save in the middle of the call disappeared, and the review could still say its coverage was complete.

## What counts as lost

- A clip of call sound that could not be saved, for any reason. These saves leave no recovery note, so a database that stays busy loses the clip.
- Sound dropped before it reached the recorder: a window change that no privacy check cleared, a check that ran late or timed out, a full holding buffer, or Recall playing a preview.
- A recording that had to start again during the call. What was said in between was never captured, and Recall cannot tell whether anyone spoke.
- A microphone clip that is gone for good. This applies to Zoom notes too.

A microphone clip that is only waiting in a recovery note is not lost. It joins the review once it is recovered.

## What does not count

Dropped sound counts only if it was audible, using the same level and shortest length as the recorder's own check for speech. Silence dropped after a window change no longer makes a review incomplete. Before this, it did at the end of a call.

## How it works

`HeldSystemAudio` adds up the audible sound it drops. The final check of a call reads that total. `StreamRecorder` marks the call it belongs to when a clip is lost or recording has to start again. A lost microphone clip is reported to `MeetingController` with its times, because the microphone does not know about calls. The controller matches it to the call it overlaps, even if it arrives after the review.

Nothing about what is captured, filtered or saved has changed.

## Why the clip is not kept

Keeping it would need a recovery note, which `meeting-audio-storage.md` rules out for automatic sound. A pause does not remove notes that were already waiting. A note for call sound would need to be found and removed by a pause, a lock, Stop Meeting Notes or a withdrawn approval, including after a restart, when Recall no longer knows which notes came from a call.

## Limits

Gaps in microphone capture, such as a change of device, are not reported. Only lost clips are.

A click shorter than 0.15 seconds does not count, but many of them in one call add up.

Tests use generated audio and scripted signals. `MeetingEndTests.swift`, `LostSoundTests.swift` and `MeetingCoverageTests.swift` cover this.
