# A pause drops the microphone clip still being saved

A microphone save can wait up to about 30 seconds when the database is busy. `StreamRecorder` is occupied for that whole time, so a pause could not reach it. The save then finished as if nothing had happened. It either added the row or left a recovery note, and the next sweep brought the clip back. The pause also deleted saved clips row first, so a busy database could keep both the row and the audio.

## What happens now

`MicSaveGate` carries the pause around the busy recorder. `AudioRecorder` counts each pause and each delete of recent audio before it waits for anything. The recorder notes which request it has answered. Between the two, no microphone clip can be saved. A pause that is undone straight away still counts, because the number has moved.

The save also reads the saved recording state, as manual system audio already does. `control.json` changes before the recorders hear about it.

Both are checked before the file is written, on every database attempt, inside the transaction, after the commit, and before and after the recovery note. A refused save removes its file and its note.

Deleting a dropped clip now removes the audio file first and the row second. If the row cannot be removed, it is tried again at the next change of state.

## Which stops drop the clip

Pause and Delete Recent drop it. Lock, sleep and quit keep it, because that audio was allowed when it was heard and the README promises it is saved.

System audio keeps its own rules. The end of a call and its privacy stops are unchanged.

A clip whose save had already ended, saved or put off, before the pause follows the old rule. Clips waiting for transcription go. Clips waiting in a recovery note stay.

## Limits

If the app dies after the recovery note is written and before the check that follows it, a pause that landed in between is missed and the next launch recovers the clip.

If the app dies before a leftover row is removed, the row stays with its times but no audio.

A `control.json` that cannot be read counts as paused, as it does everywhere else, so a clip being saved at that moment is dropped.

Tests use generated audio and a second database connection that holds the lock. `MicPauseSaveTests.swift` covers them.
