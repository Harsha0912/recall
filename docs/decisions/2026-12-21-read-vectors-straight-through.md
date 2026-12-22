# Read vectors straight through when nothing narrows the search

Meaning search compares the query with every stored vector. For each vector it also looked up the moment and the shared vector, three separate lookups per row, and SQLCipher takes a lock and often decrypts a page for each.

When a search has no app, speaker, time or sharing filter, `MeaningSearch` now reads the shared vectors once, in the order they're stored, and keeps one score per vector. It then reads the list of chunks and picks the best ones. A vector that many moments share is scored once, and each page is copied into one reused buffer, with no new array for each vector.

- **Same results.** The chunks are read in the same order as before, so ties fall the same way. A test compares it with the filtered scan, which still does every lookup.
- **Recordings of Recall's own windows** are left out unless a search picks an app. The scan doesn't look at apps, so it picks four times as many moments as wanted, plus 100, and then drops those recordings. If too few are left, it starts again the old way.
- **Changes during a search.** The scores belong to vector ids, which SQLite can reuse after a delete. If anything was deleted while the scan ran, it starts again the old way. A moment indexed while the scan runs can be missed, or judged on only some of its chunks, until the next search.
- **Saving isn't held up.** Each page is copied out while the database is locked, and scored after the lock is let go. That leaves a gap in which a waiting save gets its turn.
- **Memory.** Four bytes per shared vector while the search runs, about 1 MB for 90 days.

Reading in parallel on several connections was slower at 90 days. All connections in one process share one page cache and its lock here. The readers waited for the lock, and a scan on one connection pushed the others' pages out of the cache.
