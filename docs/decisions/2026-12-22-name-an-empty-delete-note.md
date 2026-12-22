# Name an empty delete note before the first rewrite

This builds on [Rewrite both search indexes after every delete](2026-12-21-rewrite-both-search-indexes-after-every-delete.md).

Recall remembers which delete note it has already rewritten the search indexes for, so a blocked journal doesn't repeat the work. That needs an ID in the note. Older versions always left an empty one, and this version falls back to an empty one if the ID can't be written.

With an empty note and another process holding an old read open, every try, five seconds apart, rewrote both indexes again. Each rewrite added a full copy to the journal, because the journal can't be emptied while that read is open. On made-up data with a 9 MB index the journal grew by 9 MB each time.

## What we chose

- **An empty note gets an ID first.** It is written into the existing file under the database's write lock, so it can't replace the ID of another delete, and the note never disappears. After that, one rewrite is enough while Recall runs, as with any other note. If the database is too busy to add the ID, one extra rewrite is possible.
- **If the ID can't be written, Recall waits longer each time.** The next rewrite comes after 1 minute, then 2, 4 and so on, up to an hour. In between it still tries to empty the journal, but keeps the note, because it can't tell whether an empty note belongs to a newer delete. A backup or safety copy can't be made while the note is there, so it can also have to wait that long.
- **A new delete never waits.** It always rewrites at once. If its note can't be given an ID either, it lengthens the wait too.

A restart forgets what was rewritten, so the next start rewrites once more, as before. Older versions only check that the note exists. No table, column, index or stored format changes.

## What this doesn't change

A rewrite that fails because the disk is nearly full is still tried every five seconds when the note has an ID.

Tests are in `FullIndexRewriteTests.swift` and use made-up data.
