# Recover a pending media row inside one write transaction

The app, the command line tool and the MCP server each run the media sweep when they open the data folder. Two of them can find the same `.row` file at once. Recovery used to check whether the file already had a row and then insert one as two separate steps, so both processes could pass the check and save two rows for one recording. That file was then transcribed twice, and deleting one row to free space deleted the file the other row still pointed at.

## What we chose

`PendingMediaRows.recover` now runs the check and the insert inside one `BEGIN IMMEDIATE` transaction. SQLite gives the write lock to one process at a time, so the second process waits, then sees the row the first one saved and only deletes the `.row` file. A busy lock is retried as before, and each retry runs the check again.

`RecallDatabase.insertVideo` now uses `inWriteScope` instead of `inTransaction`. Called on its own it still opens its own transaction. Called inside the recovery transaction it uses a savepoint, because SQLite cannot start a transaction inside another one.

Before it inserts, recovery also checks again, inside the transaction, that the `.row` file still holds the same row and that the media file is the one it checked before the wait: same file number, size and modification time. A "delete recent" can run while recovery waits for the lock and remove both files. Without this check recovery still saved a segment and its frames for the deleted recording. When the check fails, recovery saves nothing and leaves whatever is left for the next sweep. Comparing only the path and size was not enough, because a valid encrypted file of the same length put at the same path passed.

## Why not a unique index on `file`

A unique index would stop duplicates for every writer, but it needs a schema migration, and existing databases that already hold duplicate rows would fail that migration until someone decides which row to keep. The only path that can insert a row for a file that another process may also insert is recovery, so locking that path is enough.

## What it costs

Recovery holds the write lock while it reads the list of media files, once per pending row. Recovery already read that list for every pending row before this change, and pending rows are rare, so other writers wait only briefly.

## Where to look

- `Sources/RecallStorage/PendingMediaRows.swift`
- `Tests/RecallStorageTests/MediaSweepTests.swift`: `aPendingRowSavedByAnotherProcessMidRecoveryIsNotSavedTwice` and `aPendingVideoRowIsRecoveredWithItsFrames`
- `Tests/RecallKitTests/PendingRecoveryDeleteTests.swift`
