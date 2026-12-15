# Delete pending media before the rows when deleting recent history

`RecentDeleter.delete` deleted the rows in range first and then the recent media still waiting for its row (the media file and its `.row` file, through `PendingMediaRows.discard`). Pending media recovery runs in the app, the command line tool and the MCP server. If it took the write lock between those two steps, it found the `.row` file and the media file both still there and saved the row. The discard then deleted the files, so a segment and its frames pointed at a deleted recording, and what the user had just deleted came back in the timeline. The same happened after a crash between the two steps: the next sweep saved the row again.

## What we chose

`RecentDeleter.delete` now runs `PendingMediaRows.discard` first and deletes the rows after it. By the time the rows are deleted, no `.row` file in range is left for recovery to find. The report still counts the discarded files in `filesDeleted`.

This closes the window where recovery starts after the discard. A recovery that read a `.row` file before the discard and then waits for the lock is handled by the check that recovery does again inside its transaction (pull request #535, `2026-12-14-recover-a-pending-media-row-in-one-transaction.md`).

## What it costs

If the delete stops after the discard, for example because the database stays busy or the app crashes, the pending media in range is gone but the saved rows in range are still there. The user sees the delete fail and runs it again. We chose this over the old order because the user asked for the deletion: a delete that stops halfway now errs toward deleting, never brings back something already deleted, and never leaves a row for a deleted file.

We did not move the discard inside the delete transaction. A delete that cannot get the write lock would then keep the pending media, and recovery would save it later.

## Where to look

- `Sources/RecallKit/RecentDeleter.swift`
- `Tests/RecallKitTests/DeletePendingMediaFirstTests.swift`: `recoveryRunningMidDeleteBringsBackNoPendingVideo`
