# Add Zoom's own sound once an accepted call is confirmed

This replaces the Zoom rules in [Consent for one meeting](2026-12-19-meeting-consent.md) and [Meeting presence sources](2026-12-19-meeting-presence-sources.md). It also replaces what [Review a completed meeting locally](2026-12-19-meeting-notes-review.md) and [Keep the meeting decision separate from manual Call Mode](2026-12-19-meeting-notes-and-automatic-call-mode.md) say about Zoom using only the microphone. They kept Zoom to microphone notes because it has no call signal of its own.

## The signal

Zoom starts a helper named `CptHost` from inside its own app. Community tools use it as the sign that a meeting is running, and Zoom 7.2.5 ships it as `us.zoom.CptHost`. `ZoomCall.swift` accepts it only if its file is inside the Zoom app that is using the microphone, the same user runs it, and it started after that copy of Zoom. The last rule rejects a helper left over from a crash. Reading it needs no permission.

A call is confirmed when Zoom uses the microphone, that helper is running, and no other supported app claims a call. Output is not required, because a quiet meeting may play nothing. Recall also remembers which helper it was, by process ID and start time and in memory only. Another helper means another call: the notes end, and the new call gets its own offer.

If Zoom neither listens nor plays for a moment while the helper runs, such as when changing to AirPods, that is a gap and not the end. A **Skip** or **Stop** still counts afterwards. Notes that were accepted end there, and Recall does not offer them again during that call.

## Consent

Zoom still offers only Off and Ask. Each call needs its own acceptance. Accepting marks microphone notes, as before. Zoom's sound starts only on a fresh confirmation after that, through an approval for Zoom alone. That approval is renewed about once a second, and the privacy checks run each time. A microphone test in Zoom's settings should not start the helper, so accepting then should not turn on Zoom's sound.

If Zoom is excluded or hidden from AI apps, or the approval is refused, the notes stay on the microphone and Recall does not ask again during that call. Hiding Zoom from AI apps also keeps its sound off. The hidden list is read again at every renewal, about once a second: hiding Zoom during a call stops its sound. If the list can't be read, there is no sound. The offer says when Zoom's sound stays off, the review says it wasn't added or that it stopped, and sound that was not in the offer never starts in that call. If Zoom's sound stops after it started, Recall discards the unsaved part and the notes carry on with the microphone. They end only if the microphone is not working either. Pausing, locking, **Stop Meeting Notes** and turning Zoom off still end the notes at once. After Zoom's sound is refused or lost, the helper no longer matters and the notes run until Zoom stops using the microphone.

Deleting history in the app ends the notes and forgets their review, as it does for Teams. `recall delete` also drops [a Zoom clip that is still being saved](2026-12-21-a-delete-drops-the-system-audio-clip-being-saved.md).

If the helper is missing at one check, Zoom's sound stops at once and does not come back during that call, but the microphone notes carry on. One failed lookup or a helper that restarts should not end the notes. If it is missing before the sound has started, the offer or the accepted notes stay, and the sound starts at the next confirmation. Recall [saves the sound up to the last confirmation](2026-12-21-save-the-last-words-when-a-call-ends.md) instead of discarding it, because at a normal end the helper may quit a moment before Zoom lets go of the microphone.

The call ends when Zoom stops using the microphone. If that is within 5 seconds of the helper going away, it counts as a normal end: the review stops at the last confirmation and does not say that sound was lost. The 5 seconds are a guess until a real call has been measured. Without a working microphone, a missing helper ends the notes.

## What the review says

A review remembers whether Zoom's sound was in use when it ended. Without it, the review shows only microphone lines and says Zoom's sound wasn't added, so other people may be missing. As with [Google Meet](2026-12-21-google-meet-notes-use-the-microphone.md), a review with only the microphone says its coverage is incomplete until the last words are transcribed. If Zoom's sound was lost partway, the review keeps the lines it has and says Zoom's sound stopped, so other people may be missing.

If Zoom's sound starts more than 3 seconds after the notes, for example because the helper appeared late, the review says that Zoom's sound was on for only part of the call and that other people may be missing. The copied context says so too. This stays even when the end was saved. The 3 seconds allow for the ordinary second or two between two checks.

## Limits

Zoom does not document the helper. If a version stops using it, the notes fall back to the microphone. If a version ever leaves the helper running after a call while Zoom stays open, a later microphone test would look like a call. Zoom's sound would still start only if the person accepted that offer. Recall could refuse a helper that already confirmed an earlier call. If muting releases the microphone, that rule would also drop Zoom's sound after unmuting, so it waits until a real call shows how the helper behaves. A helper that restarts between two checks looks like a new call, so Recall asks again. Accepting before the call is confirmed leaves the first moments with microphone lines only. Tests use scripted signals and stand-in processes. No real Zoom call has been tried, so when the helper starts, whether it runs in a waiting room or a microphone test, whether it ever stops for a moment during a call, and whether muting releases the microphone are unverified.
