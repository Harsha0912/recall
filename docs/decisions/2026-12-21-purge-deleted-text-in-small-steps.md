# Purge deleted text in small steps

A delete, and every cleanup that removes old text, rewrote both search indexes with one FTS5 `optimize`. It held the write lock and the app's only connection until it finished, so nothing could be saved or searched. The wait grew with the whole history, not with what was deleted.

## Decision

`SearchIndexRewrite` does the same rewrite with FTS5's `merge` command, a few hundred pages per transaction, and lets waiting saves and searches in between steps. A delete still reports success only after the last step and the journal checkpoint.

- **Done means no old segment is still being read.** FTS5 suggests repeating `merge` until nothing changes. Saves between steps add segments, and `merge` can then report no work while the old rewrite is unfinished. The first step makes every old segment an input of one merge, and FTS5 drops them all when that merge ends. So the purge reads FTS5's structure record after each step and stops when none of them is listed as an input. Segment ids alone can't tell, because FTS5 reuses them at once. If the record can't be read, the purge falls back to one full rewrite.
- **Every segment is rewritten, even a single one.** `optimize` skips an index that already has one segment. FTS5's `secure-delete` removes a deleted word from the pages, but the `_idx` table can keep a copy of the word that began a page. So the first step adds a placeholder entry and removes it in the same transaction before merging, which makes FTS5 rewrite the old segment.
- **A purge is marked pending before the delete commits.** If Recall stops partway, the next launch finishes it. Each delete writes its own mark, so an older purge can't clear the mark of a newer delete.
- **Waiting for a reader doesn't repeat the rewrite.** If only the checkpoint is left, the mark says so.
- `usermerge` is set to 2 in both indexes so small new segments don't stall the rewrite. It is an FTS5 setting, not a schema change, and older versions of Recall read the index as before.

## Limits

The whole index is still rewritten, so a delete takes at least as long to report done as before. Saving and searching wait for one step at a time instead of all of it.
