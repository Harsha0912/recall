# The one-time rewrite of an old history uses the disk, not memory

December 22, 2026

A database made before deletes zeroed freed pages is rewritten once with `VACUUM`, so text deleted back then is gone from the file. SQLCipher keeps the temporary copy in memory by default, so the rewrite needed about as much memory as the history is big.

- `PRAGMA temp_store = FILE` applies to this one step only. Other work, such as sorting, can write temporary files that are not encrypted. The copy `VACUUM` makes is encrypted: with generated data on a cloud Mac, a write check that caught readable text in a sort file found none in this one.
- Extra memory on a generated 520 MB history fell from about 604 MB to 10 MB. The rewrite took about 5 seconds instead of 4, and used up to twice the size of the new file on disk while it ran.
- The database counts as done only after the journal is emptied. Until then the old pages can still be in the main file. If another program is reading, the app tries that last step again every 30 seconds, up to 10 times, without a second rewrite. After that, the next launch starts over. This replaces the part of "One-time VACUUM for databases made before secure delete" in DECISIONS.md that wrote the row even when the checkpoint was busy.
- The journal is emptied before the space check and after a failure. Otherwise a failed rewrite could leave the disk full. If another program is reading at that moment, the space comes back at a later checkpoint instead.
- Skipping the rewrite on Macs with little memory was rejected, because the deleted text would stay.
