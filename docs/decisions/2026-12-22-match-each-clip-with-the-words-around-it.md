# Match each clip with the words around it before saving

This extends [Carry a spoken password cue into the next transcript segment](2026-12-14-carry-a-spoken-password-cue-into-the-next-segment.md). `StreamWorker` used to remember only the last line it had handled on its own stream. It now goes by when words were recorded, on both streams.

## What we chose

- **Look the words up.** Before a clip is saved, `StreamWorker` reads the lines around it from the database and adds what this run has heard (`HeardWords`). Text transcribed from a file the user supplies is matched only with that file.
- **Both sides of a call.** Each line is matched with the latest earlier line on its own stream, then with the latest earlier line on the other one. A cue can hide the start of more than one reply.
- **Earlier clips go first.** Clips on the same stream that lead up to a new one and have no words yet are transcribed first, oldest first. If one fails, `StreamWorker` only listens to the clips just before the new one, saves the new one, and leaves the rest to the catch-up, in order. While the speech model is unavailable, the new clip waits in line too.
- **The other side is heard too.** If the other stream has a clip from the same moment without words, `StreamWorker` gives it a moment when it is already being transcribed. Otherwise it listens to that clip itself, only to learn its words. That side still saves its own clip.
- **Only the last minute goes first.** After a long stretch without the speech model, a new clip waits for the clips of the last 60 seconds. `StreamWorker` listens to the one just before those, to know its words, and leaves the rest to the catch-up. That way a pause can't drop a new clip because it was waiting for a long backlog. Clips that did not fit in the queue are still dropped by a pause, as before.
- **The start of a clip** that does not directly follow another line is hidden if it looks like a password and something in the 10 seconds before it is unknown: a first word that mixes letters and digits, or at least three digits in a row. Ordinals, times and sizes such as "2nd", "3pm" and "4K" are left alone. This goes by looks, so it can hide a year or a large number.
- **What counts as unknown.** `SoundLosses` keeps, in memory, the moments when a stream started, stopped, had a gap, or lost sound to a pause, a delete, a failed save, the speech check or the loudness limit, and the time a stream should have been recording but was not. A clip without words yet, sound the model found no words in, and an other side that did not finish in time count too. Clips from before Recall started count as unknown. These are the usual cases, not every possible one. A start that looks like a password is also hidden when a recent line just before it ends in a cue such as "password is".

Lines that are already saved are read, never rewritten. There is no new table, column or stored format.

## Pause and delete

A pause drops a new clip that is still waiting for words around it, as it does a queued one. A delete cuts what `HeardWords` has heard so far down to general cues such as "password is".

## What it costs

- This is best effort. It can miss some spoken passwords.
- A clip can appear later when clips around it have no words yet.
- A clip from the other side is sometimes transcribed twice.
- The last eight words of each line in the 32 most recent clips stay in memory. They are masked too, and `HeardWords` never writes them anywhere.

## Where to look

- `Sources/RecallAudio/HeardWords.swift`
- `Sources/RecallAudio/SoundLosses.swift`
- `Sources/RecallAudio/StreamWorker+WordsBefore.swift`
- `Sources/RecallAudio/ChunkTranscriber.swift`
- `Sources/RecallAudio/TranscriptRedactor.swift`
- `Tests/RecallAudioTests/ClipStartTests.swift`
