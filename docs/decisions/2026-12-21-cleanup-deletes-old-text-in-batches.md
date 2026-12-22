# Cleanup deletes old text in batches

A cleanup deleted every expired moment and transcript in one transaction. With FTS5's `secure-delete`, each deleted moment removes its words from every index segment one at a time, so the write lock was held for seconds.

`RecallDatabase.deleteText(startedBefore:)` now deletes the oldest rows in small transactions and lets waiting saves and searches in between. The batch size follows how long the last one took and aims for about 40 ms.

- The cleanup's own transaction still runs the original delete afterwards, so anything that became old in between goes too, along with pins and time away.
- Each batch marks a purge as pending. A cleanup that stops partway is finished by the next one, and what it had already deleted is still purged.
- Old text goes first. If it fails, no audio or video rows have been removed yet.

A delete the user asks for still removes its rows in one transaction.
