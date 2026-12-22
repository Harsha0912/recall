# Rewrite both search indexes after every delete

Recall reports a delete as finished only after both search indexes have been rewritten in full and the journal is empty.

## What we chose

- **Always a full rewrite.** Each one first adds an empty row and removes it again in the same transaction. That way every text delete takes the same path.
- **The note comes first.** Delete Recent writes it, and flushes it to disk, before it changes anything. Cleanup writes it before its deletion commits. If Recall stops before the rewrite, the next start finishes the job. If the note can't be written, the deletion rolls back and Recall reports an error.
- **A cleanup that can't write its note stops there.** Expired text stays, and so do the audio and video that the same step would have removed. Expired local-only video, and recordings already moved to Google Drive, may have left this Mac by then. The storage limit isn't checked until the next cleanup, six hours later or when Recall starts. `recall status` shows the error on its Retention line. A cleanup that deletes no text needs no note.
- **On a completely full disk the note changes nothing for that step.** The note can't be written there, not even empty. But deleting expired text already failed there without it, because the database needs room to delete. We ran the earlier version on a full disk image with none, a few minutes, one hour and six hours of expired text, with the journal empty and in use. It freed space only when no text had expired and the journal still had room, and such a cleanup writes no note. That history had no local-only video and Google Drive was off, so those weren't measured.
- **Each note is unique.** A rewrite removes only the note it read before it began, so it can't clear one left by a later delete in another process.
- **A blocked journal doesn't repeat the rewrite.** If another reader keeps the journal busy, Recall remembers in memory which note it has already rewritten for and retries only the last step. After a restart it rewrites again.

## What it costs

A delete always takes as long as a full rewrite, and saving waits meanwhile. While `recall delete` is running, `recall status` can say a scrub is pending, and the app can repeat the rewrite once.

No table, column, index or stored format changes. Older versions only check that the note exists.

## Where to look

- `Sources/RecallStorage/RecallDatabase+Purge.swift`
- `Sources/RecallStorage/RecallDatabase+Delete.swift`
- `Sources/RecallKit/RetentionJob.swift`
- `Tests/RecallStorageTests/FullIndexRewriteTests.swift`
- `Tests/RecallKitTests/RetentionRewriteTests.swift`
