# Match each clip with the words around it before saving

This extends [Carry a spoken password cue into the next transcript segment](2026-12-14-carry-a-spoken-password-cue-into-the-next-segment.md). `StreamWorker` used to remember only the last line it had handled on its own stream. It now goes by when words were recorded, on both streams.

## What we chose

- **Look the words up.** Before a clip is saved, `StreamWorker` reads the lines around it from the database and adds what this run has heard (`HeardWords`). Text transcribed from a file the user supplies is matched only with that file.
- **Both sides of a call.** Each line is matched with the latest earlier line on its own stream, then with the latest earlier line on the other one. After that it is matched with the other stream's older lines from the last 10 seconds. Those may only hide words that can't be part of a cue, so "password is" stays there for the next line. A cue can hide the start of more than one reply.
- **Earlier clips go first.** Clips on the same stream that lead up to a new one and have no words yet are transcribed first, oldest first. If one fails, `StreamWorker` only listens to the clips just before the new one, saves the new one, and leaves the rest to the catch-up, in order. While the speech model is unavailable, the new clip waits in line too.
- **The other side is heard too.** If the other stream has a clip from the same moment without words, `StreamWorker` gives it a moment when it is already being transcribed. Otherwise it listens to that clip itself, only to learn its words. That side still saves its own clip.
- **The start of a clip** that does not directly follow another line is hidden if it looks like a password: a first word that mixes letters and digits, or at least three digits in a row. Ordinals, times and sizes such as "2nd", "3pm" and "4K" are left alone. This goes by looks, so it can hide a year or a large number.

Lines that are already saved are read, never rewritten. There is no new table, column or stored format.

## Pause and delete

A pause drops a new clip that is still waiting for words around it, as it does a queued one. A delete cuts what `HeardWords` has heard so far down to general cues such as "password is".

## What it costs

- A clip can appear later when clips around it have no words yet.
- A clip from the other side is sometimes transcribed twice.
- The last eight words of each line in the 32 most recent clips stay in memory. They are masked too, and `HeardWords` never writes them anywhere.

## Where to look

- `Sources/RecallAudio/HeardWords.swift`
- `Sources/RecallAudio/StreamWorker+WordsBefore.swift`
- `Sources/RecallAudio/ChunkTranscriber.swift`
- `Sources/RecallAudio/TranscriptRedactor.swift`
- `Tests/RecallAudioTests/ClipStartTests.swift`
