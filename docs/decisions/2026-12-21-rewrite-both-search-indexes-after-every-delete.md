# Rewrite both search indexes after every delete

Recall reports a delete as finished only after both search indexes have been rewritten in full and the journal is empty.

## What we chose

- **Always a full rewrite.** Each one first adds an empty row and removes it again in the same transaction. That way every text delete takes the same path.
- **The note comes first.** Delete Recent writes it, and flushes it to disk, before it changes anything. Cleanup writes it before its deletion commits. If Recall stops before the rewrite, the next start finishes the job. If the note can't be written, the deletion rolls back and Recall reports an error.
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
