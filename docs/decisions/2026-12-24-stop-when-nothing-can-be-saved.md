# Stop recording when nothing can be saved any more

When SQLCipher reads a damaged page, it refuses every later save on that connection. The app uses one connection for everything, so it lost all new screen text, sound and video until it was opened again. The menu said "Recording Error", but not that nothing was being saved.

Measured with a made-up history, one damaged page at a time, in 11 places: all 200 later saves failed each time. Later saves fail with other errors than the first, often as a "read-only" database.

## What Recall does now

1. A failed save of screen text, sound or video with one of those errors makes Recall look closer, within about 5 seconds.
2. It tries a small read and an empty write on the same connection. If both fail because of damage, it waits 2 seconds and tries both again.
3. Only if all four fail does it stop recording. The menu says **Not Saving** and the icon changes. Until every recorder has stopped, it adds "Stopping…". After that, one window says what happened. A recorder that still hasn't stopped is named.

**It must never stop by mistake.** A busy database, a full disk, a disk that is gone and a missing `recall.db` don't count and behave as before. If one of the four tries works, recording goes on, and the next failed save starts a new look.

**The window** says the same the first time and when it comes back: open Recall again. It may then record again until something reads the damaged part, and that can be right away. If the message returns, the same can help again, but Recall can't repair the history yet. The window also says that old recordings can't be deleted to make room. It doesn't bring Recall to the front, so it doesn't take the keyboard from another app. It [holds nothing up](2026-12-23-an-open-message-holds-nothing-up.md), including a quit, and doesn't appear while Recall is quitting.

**What stays open:** search, Timeline and meeting notes, so typed notes aren't lost. Looking things up may fail until Recall is opened again. The local server for AI apps stops with the recorders. Until Recall is opened again, it starts only if someone switches it off and on. Remote access for paired AI apps stays as it was, and still stops for a pause or a lock.

**Pauses and deletes still count.** A pause deletes the last minute of speech that waits for its words, and `recall delete` still gets its confirmation. A quit waits for both. Only a recorder that is still stopping can hold that up: then `recall delete` gets no confirmation, and a quit doesn't wait for that recorder. The recorders don't start again before Recall is opened again.

## What this doesn't do

- It doesn't repair the history, and it doesn't open it again by itself.
- Damage that nobody reads isn't noticed.
- Meetings, transcripts and pins that fail to save don't start the look. Screen text, sound and video do, except video kept only on this Mac and text of Recall's own windows.
- If the history breaks while Recall opens or the Mac wakes up, screen text may never start. Then a sound or video that fails to save starts the look.
- A pause can't delete the database entries of that last minute while nothing can be saved, only the sound itself. If a clip began before that minute, its older part is lost too.
