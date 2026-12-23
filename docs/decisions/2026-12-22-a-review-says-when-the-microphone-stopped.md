# A review says when the microphone stopped

This extends [A review says when any sound from the call was lost](2026-12-21-a-review-says-when-call-sound-was-lost.md), which left out gaps in microphone capture. When a headset connects or the microphone changes, Recall waits a second and starts the microphone again. What was said in between was never captured, and the review could still say its coverage was complete.

## What counts

A second or more without microphone sound, inside the call, while Recall was meant to be recording it:

- the microphone changed, a headset connected or disconnected, or capture had to start again
- it stopped delivering sound without saying so
- it had not come back when the call ended
- Recall has no permission to use it
- Recall left the microphone out while it played a recording

Recall cannot tell whether anyone spoke, so the review says that parts of the call may be missing.

## What does not count

- Silence. A quiet or muted microphone still delivers sound.
- A pause, sleep or a lock. Each of these already ends the call's notes, and that review is already incomplete. The time away is not counted against the next call.
- A Mac with no microphone connected. There was nothing to record. Recall asks macOS which microphones exist each time it tries to start, because a microphone that fails to start for a moment is still a gap. If macOS can't list them, Recall counts one as connected. It asks in the background, so a slow answer doesn't hold up a pause or a delete.
- Less than a second inside the call. Headsets often switch as a call starts or ends, and warning about those edges would put the warning on most headset calls.

## How it works

`MicrophoneGaps` notes when microphone sound last arrived, as it arrives, so a slow save does not look like a gap. The next sound closes the gap and reports it. When a call ends, `MeetingController` also asks whether a gap is still open, so a microphone that never came back counts.

## The other sound

Zoom and browser sound needed no change. If it fails to start, Recall already marks the call incomplete. When it stops after that, the approval for it ends, the notes carry on with the microphone, and the review says the app's sound stopped.

Nothing about what is captured, filtered or saved has changed.

## Limits

System audio that stops arriving without an error is not reported. Recall cannot tell that apart from an app that is playing nothing.

If Zoom's sound joins the notes more than 3 seconds after they started, the review says that Zoom's sound was on for only part of the call. That message replaces the general one.

If the only microphone is unplugged, the gap is reported only up to when Recall next tries to start it. After it is plugged back in, the gap counts from the last try that found none, which can be about 5 seconds early. If the call ends before Recall tries again, that last part is not reported.

Tests use generated audio and scripted device changes. No real headset has been tried. `MicrophoneGapTests.swift` and `MeetingCoverageTests.swift` cover this.
