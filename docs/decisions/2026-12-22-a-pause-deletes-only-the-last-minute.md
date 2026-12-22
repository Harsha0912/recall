# A pause deletes only the last minute

A pause used to delete every clip in the transcription queue, however old. After a busy stretch that could be much more than the last moments.

## The rule

A pause deletes speech from the 60 seconds before it that has no words yet. Everything older stays and gets its words later. Sound from inside the pause is never saved, as before.

- **One rule for every waiting clip.** `StreamWorker` asks the database which clips have no words. So it does not matter whether a clip is in the queue, waits for the speech model to download, waits for the words around it, or could not be transcribed earlier. A clip that waits in a recovery note, because the database was busy, follows the rule too.
- **A clip already being transcribed** finishes and stays, as before. A clip that is only waiting for the model to load does not count as being transcribed.
- **Saved words stay.** Delete Recent removes those.

## A clip across the line

A clip that began before the last minute and ended in it is cut, and only the older part is kept. `AudioSegmentSaver.delete(segments:keeping:)` first deletes the sound of every clip that has to go. Then it writes the older parts and changes all the rows in one database step. In that order a failure can only delete too much, and once the clips are found, a busy database does not keep the last minute on disk. The whole clip goes when:

- it cannot be read,
- the older part is shorter than a second,
- the swap does not finish, for example because the database is busy or Recall stops, or
- it still waits in a recovery note.

The swap happens only if the clip's row is still there and has no words yet. So a delete of recent history at the same moment removes either the clip or its older part, never neither.

There is no new table or stored format.

## Limits

The minute counts from when the recorder hears of the pause, normally within a second.

If the Mac's clock jumps, times can't be trusted. So `RecentClips` compares the clock with one that never jumps and keeps counting while the Mac sleeps. After a jump of more than two seconds, a pause also deletes every waiting clip that was saved in the last minute, whatever its time says, and cuts none of them. After the clock is set back, new clips can keep the old, later time for a while. So a clip saved in the last minute normally also goes if its time is later than the pause, however long ago the clock changed. All this can delete a little more than a minute.

A pause now asks the database for waiting clips even when nothing is in the queue. Recording stops at once, but the menu can say "Pausing…" for longer while the database is busy.

Older clips leave the queue and come back through the catch-up. If the speech model has failed, a pause does not try it again, unless it cut a clip whose older part still needs words. They then wait for the next timed try or the next speech, both after Resume. On the heavy tier they keep their live speaker names, because the slower second check only covers clips from the queue.

## Where to look

- `Sources/RecallAudio/PausedSpeech.swift`
- `Sources/RecallAudio/AudioRecorder.swift` (`dropWaiting`)
- `Sources/RecallAudio/StreamWorker.swift` (`dropWaiting`)
- `Tests/RecallAudioTests/PauseDeletesTheLastMinuteTests.swift`
