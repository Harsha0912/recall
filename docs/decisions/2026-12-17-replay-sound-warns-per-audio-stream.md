# Replay sound warns about each audio stream before it plays

This replaces the warning wording in [Timeline plays only the selected moments](2026-12-17-timeline-plays-only-the-selected-moments.md). That note said the warning tells you "incoming audio is not recorded while it plays". The rest of that note still holds.

## What we chose

- Sound in the Timeline, in recent replay and in a moment's detail view starts muted. The first time you ask for sound, a warning in the view lists what happens to each audio stream, and sound plays only after you press Play Sound.
- The warning is built from what Recall is recording right now, as shown in the menu's status, and from the playback plan in `PreviewAudioGate`:
  - "Microphone recording pauses while sound plays."
  - "System audio recording pauses while sound plays."
  - "System audio keeps recording without Recall's own sound.", only while system audio is known to be recording and the capture filter actually applied already leaves Recall's own sound out. It is followed by "If Recall's sound can no longer be left out, playback stops and asks again."
  - "Microphone status is unknown. If it is recording, it pauses while sound plays." and the same for system audio, when Recall cannot tell. An unknown stream is never described as still recording.
  - "Recall is not recording audio right now.", when both streams are known to be off.
- The microphone always pauses. Recall has no way yet to play sound that the microphone cannot hear.
- A stream counts as unknown when its status is anything other than recording, off or missing a permission. A stream shown as off while the recording settings say it should be on also counts as unknown, because the status can lag a few seconds behind resuming or turning on call mode.
- Your answer covers that exact warning. If the status or the plan changes before you press Play Sound, the warning updates and waits for you again. If it changes while sound plays, the sound stops, playback pauses and the warning comes back. Nothing starts again on its own.
- In one open Timeline or recent replay, one answer covers every clip while the plan stays the same, including going to Live and back. Closing the view, opening another moment or losing access forgets it.
- While sound plays, the view shows which streams are paused.
- The warning does not change what Recall records. Pausing or resuming recording is still done with the usual controls, and those do not turn sound on.

## Why

The old sentence was wrong in both directions. Since system audio can leave Recall's own sound out, system audio may keep recording during playback. And when Recall cannot read its audio status, a fixed sentence claimed more than it knew.

## Cost

- A change in what is recording while you listen interrupts playback and asks again. That includes the capture filter starting or stopping leaving Recall's own sound out of a stream that is recording or unknown, even when the change would let more be recorded. A change that only affects a stream known to be off does not change the warning, so it does not interrupt.
- The status comes from the app's own status lines, which update after each capture and each settings change, so they can trail reality by a few seconds.

## Read

- `Sources/RecallApp/SoundPlan.swift`, `TimelinePlayerModel.swift`, `MomentDetailModel.swift`, `TimelineSession.swift`
- `Sources/RecallAudio/PreviewAudioGate.swift`
- `Tests/RecallAppTests/PlaybackConsentTests.swift`, `RecentReplayConsentTests.swift`
