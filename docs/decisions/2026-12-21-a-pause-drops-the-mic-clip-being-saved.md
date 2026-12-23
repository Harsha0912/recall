# A pause drops the microphone clip still being saved

A microphone save can wait up to about 30 seconds when the database is busy. `StreamRecorder` is occupied for that whole time, so a pause could not reach it. The save then finished as if nothing had happened. It either added the row or left a recovery note, and the next sweep brought the clip back. The pause also deleted saved clips row first, so a busy database could keep both the row and the audio.

## What happens now

`AudioSaveGate` carries the pause around the busy recorder. `AudioRecorder` counts each pause and each delete of recent audio before it waits for anything. The recorder notes which request it has answered. Between the two, no microphone clip can be saved. Once `AudioRecorder` has been told of a pause, resuming straight away does not save the clip, because the number has moved.

The save also reads the saved recording state, as manual system audio already does. `control.json` changes before the recorders hear about it. `recall delete` writes its request there too. A clip that started before a request the recorder has not answered yet is refused. Without that, the recorder would hear of the delete only after the busy save had ended.

Both are checked before the file is written, on every database attempt, inside the transaction, after the commit, and before and after the recovery note. A refused save removes its file and its note.

Deleting dropped clips now removes the audio files first and then their rows in one transaction. If that fails, it is tried again at the next change of state.

## Which stops drop the clip

Pause, Delete Recent and `recall delete` drop it. Lock, sleep and quit keep it, because that audio was allowed when it was heard and the README promises it is saved.

The end of a call and its privacy stops are unchanged. System audio uses the same saver, so manual Call Mode audio is also checked again after its recovery note, and its dropped clips also lose the file first.

A clip whose save had already ended, saved or put off, before the pause follows the old rule. Clips waiting for transcription go. Clips waiting in a recovery note stay.

That changed on December 22: [a pause deletes only the last minute](2026-12-22-a-pause-deletes-only-the-last-minute.md), and recovery notes follow the same rule.

## Limits

`control.json` is read twice a second, and a recorder that is still stopping delays the next read. A pause and resume that both happen before the recorder or the save looks leave no trace, so the clip is kept. Fixing that needs a stored record of the pause.

If the app dies after the row or the recovery note is written and before the check that follows it, a pause that landed in between is missed and the clip stays.

If the disk refuses to delete a recovery note and its clip, both stay and the error shows in the audio status.

If the app dies before a leftover row is removed, the row stays with its times but no audio.

A `control.json` that cannot be read counts as paused, as it does everywhere else, so a clip being saved at that moment is dropped.

Tests use generated audio and a second database connection that holds the lock. `PauseDuringSaveTests.swift` covers them.
