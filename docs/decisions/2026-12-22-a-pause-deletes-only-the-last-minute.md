# A pause deletes only the last minute

A pause used to delete every clip in the transcription queue, however old. After a busy stretch that could be much more than the last moments.

## The rule

A pause deletes speech from the 60 seconds before it that has no words yet. Everything older stays and gets its words later. Sound from inside the pause is never saved, as before.

- **One rule for every waiting clip.** It does not matter whether a clip is in the queue, waits for the speech model to download, waits for the words around it, or could not be transcribed earlier. A clip that waits in a recovery note, because the database was busy, follows the rule too.
- **A clip already being transcribed** finishes and stays, as before. A clip that is only waiting for the model to load does not count as being transcribed. A clip whose words are waiting to be saved does.
- **Saved words stay.** Delete Recent removes those.

## Sound first, rows later

The sound goes as soon as the recorder hears of the pause. This step does not ask the database, a recorder or the transcription workers for anything.

1. `RecentClips` knows the clips saved in the last minute, and those being saved right now. After a start it also loads the waiting clips from the minute before. Until that has worked, a pause also deletes every other sound file written in the last minute, unless this run of Recall gave it words or is doing so. That can include a clip that got its words just before the start, whose words stay, or the older part of a clip that a pause cut just before the start. A start during a pause deletes no such files. So if the database is busy then, a waiting clip from just before the start keeps its sound until the database is free.
2. `ClipClaims` knows which clips have words and which are getting them. A pause takes the others. A taken clip never gets words, even if a worker already holds its sound.
3. `AudioRecorder.removeSound` deletes the files of the taken clips. For a clip across the line it first reads the older part into memory.
4. `StreamWorker` then asks the database for waiting clips that memory did not know. `AudioSegmentSaver.deleteRows` removes all the rows and adds the older parts in one database step, on its own queue. So a second pause does not wait for the first. The check that a call was saved whole runs there too.

If Recall stops before the last step, the rows are left without sound, and those clips get no words.

## A clip across the line

A clip that began before the last minute and ended in it is cut, and only the older part is kept. The whole clip goes when:

- it cannot be read,
- the older part is shorter than a second,
- the swap does not finish, for example because the database reports an error or Recall stops, or
- it still waits in a recovery note.

The swap happens only if the clip's row is still there and has no words yet. So a delete of recent history at the same moment removes either the clip or its older part, never neither.

There is no new table or stored format.

## Limits

The minute counts from when the recorder hears of the pause, normally within a second.

If the Mac's clock jumps, times can't be trusted. So `RecentClips` compares the clock with one that never jumps and keeps counting while the Mac sleeps. After a jump of more than two seconds, a pause also deletes every waiting clip that was saved in the last minute, whatever its time says, and cuts none of them. After the clock is set back, new clips can keep the old, later time for a while. So a clip saved in the last minute normally also goes if its time is later than the pause, however long ago the clock changed. All this can delete a little more than a minute. If the clock was set back and the clips from before a start are not loaded yet, it can be as much as the clock went back.

A pause asks the database for waiting clips even when nothing is in the queue. Recording stops and the sound goes at once, but the menu can say "Pausing…" for longer while the database is busy.

Older clips leave the queue and come back through the catch-up. If the speech model has failed, a pause does not try it again, unless it cut a clip whose older part still needs words. They then wait for the next timed try or the next speech, both after Resume. On the heavy tier they keep their live speaker names, because the slower second check only covers clips from the queue.

## Where to look

- `Sources/RecallAudio/PausedSpeech.swift`, `RecentClips.swift` and `ClipClaims.swift`
- `Sources/RecallAudio/AudioRecorder.swift` (`removeSound`, `dropWaiting`)
- `Sources/RecallAudio/StreamWorker.swift` (`dropWaiting`)
- `Tests/RecallAudioTests/PauseDeletesTheLastMinuteTests.swift`
