# Purge deleted text in small steps

A delete, and every cleanup that removes old text, rewrote each search index with one FTS5 `optimize`. It held the write lock and the app's only connection until it finished, so nothing could be saved or searched. The wait grew with the whole history, not with what was deleted.

## Decision

`SearchIndexRewrite` does the same rewrite with FTS5's `merge` command, about 100 pages per transaction, and lets waiting saves and searches in between steps. A delete still reports success only after the last step and the journal checkpoint.

- **Done means the old segments are no longer being read.** FTS5 suggests repeating `merge` until nothing changes. Saves between steps add segments, and `merge` can then report no work while the old rewrite is unfinished. The first step makes every old segment an input of one merge. So the purge reads FTS5's structure record after each step and stops when that list of inputs is gone. Segment ids alone can't tell, because FTS5 reuses them at once. If the record can't be read at the first step, the purge does one full rewrite instead. If it can't be read later, the purge stops, and its note stays for the next try.
- **One purge at a time, in any program.** A second purge would regroup the segments, and the first could no longer tell when its own rewrite is done. So a purge holds `recall.db-purge.lock` from its first step until its note is cleared. A delete in another program waits for it, up to 2 minutes, and then does its own rewrite. If it can't get the lock, it says that scrubbing will finish later, and its note stays. A program that only finishes a pending purge doesn't wait.
- **Every purge rewrites every segment,** however many there are. As before, it first adds a placeholder entry and removes it in the same transaction.
- **Files go before the scrub.** Once the rows are gone, Recall first queues the copies on Google Drive that have to go too. Then it removes the audio and video files and any copies of the database from before an upgrade, and only then starts the rewrite. A cleanup queues only recordings of Recall's own windows, because other recordings may stay on Google Drive.
- **The journal is emptied even if the rewrite can't start or finish,** so the storage limit doesn't count it.
- **The pending note works as before.** It is written before the delete commits, each delete writes its own, and a rewrite removes only the note it read before it began. If Recall stops between steps, the next start does the whole rewrite again. A quit waits up to 20 seconds for a delete, but not longer for this step, see [a quit waits for a confirmed delete](2026-12-23-a-quit-waits-for-a-confirmed-delete.md). So until that next start, deleted words can still be in the encrypted file. `StoppedDeletionTests` kills and pauses a separate process in the middle of deletes and cleanups. It checks that the pending note is there, that the next start finishes, and that the deleted rows, words and files are gone.
- **A note without an ID is told apart by its file.** Usually it [gets an ID first](2026-12-22-name-an-empty-delete-note.md). If that fails, another delete can still leave its own empty note between two steps. Each delete writes a new file, so the purge removes the note only if it is still the same file.
- **A blocked journal doesn't repeat the rewrite.** Recall remembers in memory which note it has already rewritten for, and retries only the last step. After a restart it rewrites again.
- **`secure-delete` stays on, as before.** A delete would be faster without it, but the rewrite relies on it. Deleting a whole day in one go can hold up saving for about a second, as it did before.
- `usermerge` is set to 2 in both indexes so small new segments don't stall the rewrite. It is an FTS5 setting, not a schema change, and older versions of Recall read the index as before.

## Limits

The whole index is still rewritten, so a delete takes at least as long to report done as before. Saving and searching wait for one step at a time instead of all of it.
