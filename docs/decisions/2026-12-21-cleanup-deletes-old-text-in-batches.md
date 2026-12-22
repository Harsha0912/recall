# Cleanup deletes old text in batches

A cleanup deleted every expired moment and transcript in one transaction. The write lock was held until the last one was gone, which could take seconds.

`RecallDatabase.deleteText(startedBefore:)` now deletes the oldest rows in small transactions and lets waiting saves and searches in between. The batch size follows how long the last one took and aims for at most 100 ms.

- The cleanup's own transaction still runs the original delete afterwards, so any text with an old date that was saved in between goes too, along with pins and time away.
- Each batch writes the pending note, with a new ID, before it commits. Only the first one waits until the note is safely on disk, because that wait took longer than the deletion. If a rewrite clears the note in between, the next batch waits again. A stop can leave an older ID in the note, but the note is still there.
- The app's check for a pending rewrite waits until the batches are done. Otherwise it could rewrite both indexes again and again during a long cleanup. This covers only the app's own cleanup. While `recall retention run` works in another program, the app can still do that extra work, which is slower but safe.
- If a cleanup stops partway, the next start rewrites the search indexes for what was already deleted, and the next cleanup deletes the rest.
- Old text goes before expired audio and video. If deleting it fails, those stay until the next cleanup.
- If any text is old enough to go, copies of Recall's own windows go before it, together with their video, in one transaction. Their video files are deleted right after that, before any other text. A copy can show text that is about to be deleted, so it goes first even if the cleanup stops partway. If Recall stops between the transaction and the file, the next cleanup removes the file.

A delete the user asks for still removes its rows in one transaction.
