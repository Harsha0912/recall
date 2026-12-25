# Let go of each file piece once it is read

December 24, 2026

`EncryptedFileStore.read(upTo:from:)` reads a file one piece at a time. It appended every read to an empty `Data`, so a complete piece was in memory twice for a moment. The database backup reads parts of 64 MB this way. Encrypting a recording, reading it back and comparing a copied file with its original use pieces of about 1 MB.

Now a first read that brings the whole piece is returned as it is. Shorter reads are still joined. The pieces, the end of the file and read errors stay the same.

Each read also runs in its own autorelease pool. `FileHandle` can leave what it read in the surrounding pool, where it stays until that pool is emptied. In a plain loop that kept every earlier piece in memory.

**Measured** outside Recall on macOS 27.2, with a small program that read a made-up file of 400 MB in parts of 64 MB and hashed each part. This is the highest memory of the whole program, the same to within 1 MB in three rounds:

| Around each part | Before | Only the first change | Both changes |
|---|---|---|---|
| Nothing | 482 MB | 418 MB | 98 MB |
| An autorelease pool | 162 MB | 98 MB | 98 MB |
| An async task that pauses after each part | 162 MB | 98 MB | 98 MB |

The backup waits between parts, so the last row is the closest to it. The backup itself was not measured. A last part shorter than 64 MB is still joined, so a database smaller than one part gains nothing from the first change.

With pieces of 1 MB and no pool around them, the highest memory went from about 405 MB to 3 to 4 MB. Nearly all of that comes from the second change.

In that program, all versions read the same bytes from the made-up file.

**Not run:** a last small check of the old and new loop side by side. It would have shown whether both ask for the same sizes and give the same result for short pieces, an early end, an empty file and a read error before or after some pieces. It would also have shown whether the new loop returns a complete piece without copying it, and whether objects left by one read are gone before the next. `ReadPieceTests` covers the new loop's side of this, but when this note was written the change had not been compiled in Recall and those tests had not run.

The cost is one autorelease pool per read. `ReadPieceTests` checks the pieces, that a complete one is not copied, and that an object a read leaves in the pool is gone before the next read. No test measures memory.
