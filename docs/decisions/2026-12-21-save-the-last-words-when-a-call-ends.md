# Save the last words when a detected call ends

This replaces one rule in [App-scoped meeting system audio](2026-12-19-app-scoped-meeting-system-audio.md): revoking automatic capture no longer always discards the open chunk. The end of a call saves it. Every other stop still discards it.

## Why

The recorder treated a call that ended the same way as a pause or a lock. It dropped the open chunk, plus up to two seconds of audio still waiting for a privacy check. A sentence spoken just before the call ended was lost unless about three seconds of quiet followed it, and the review did not say so.

## Which stops count as the end of a call

The end of a call is an accepted presence sample that no longer confirms it: nothing active, uncertain, possible only, or a different app. Uncertain counts because Teams can release its call signal before its sound stops.

Everything else is a privacy stop: pause, lock, sleep, manual Call Mode, Stop Meeting Notes, a changed preference, an exclusion, lost permission, a failed renewal, a stalled reader, an expired approval, deletion and quitting. A session that is already ineligible when the sample arrives is a privacy stop too.

## What is kept

The approval becomes an ending grant for one generation. It cannot start a stream, accept a packet or be renewed. New audio is refused before the call returns. The grant covers audio up to the last confirmation, which is also where the review ends. Samples after that are cut before the ending is written.

Capture stops first. Then one more privacy check runs with the same rules as any other: permission, the app's identity, exclusions, private windows, lock and pause. Nothing from the ending is written until it passes, including a chunk that was already on its way to storage. A window change that no check has cleared still drops the audio that followed it.

A privacy stop at any point before the row is committed clears the grant, and the save rolls back. Pause, lock and permission are read again on every storage attempt, so a stop that has not reached the recorder yet still counts. Automatic saves still create no recovery records.

The check and the save run in a task of their own. Whatever reaches the end first starts them, and that can be the timer for an expired approval, which is cancelled as soon as the end is handled. If the cancel came before the check began, the check was refused and the last words were dropped. Cancelling the task that started them no longer stops them, and the timer no longer does this work itself, so it can't cut off the start of the next call either. No privacy stop relies on cancellation: each clears the grant, fails one of the checks above, or discards the clip.

## What the review says

A Teams or Webex review starts as incomplete. It becomes complete only when the recorder reports that the ending was saved, or that there was no speech to save. It stays incomplete after a privacy stop, a failed or stalled check, a failed write, audio dropped after a window change, or speech heard after the last confirmation. The same speech check that skips clips without words decides that, so a hang-up sound should not count. A pause that removes the clip before it is transcribed makes it incomplete again.

## Limits

Presence is sampled about once per second. Words spoken in the last second can fall after the last confirmation. They are cut and the review says so. Keeping them would mean guessing when the call ended.

A chunk that closes by its own rules while the call is still approved is saved as before. It can include sound from after the last confirmation, up to the moment Recall notices the end.

Tests use generated audio and scripted signals. They cannot show which signal a real Teams call sends first when it ends.

## Where to look

`SystemAudioInput+MeetingEnd.swift` runs the final check. `StreamRecorder.swift` and `MeetingClip.swift` cut and save the clip. `MeetingController.swift` decides which stops end a call. `MeetingEndTests.swift` and `MeetingCoverageTests.swift` cover the end of a call, privacy stops that race it, failures and the next call.
