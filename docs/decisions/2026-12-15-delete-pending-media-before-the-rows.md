# Discard pending media before committing recent history deletion

`RecentDeleter.delete` deleted the rows in range first and then the recent media still waiting for its row (the media file and its `.row` file, through `PendingMediaRows.discard`). Pending media recovery runs in the app, the command line tool and the MCP server. If it took the write lock between those two steps, it found the `.row` file and the media file both still there and saved the row. The discard then deleted the files, so a segment and its frames pointed at a deleted recording, and what the user had just deleted came back in the timeline. The same happened after a crash between the two steps: the next sweep saved the row again.

## What we chose

Recent deletion takes the database write lock and runs all row deletions before discarding pending media. For a bounded range, pending recordings qualify by modification time from the start inclusive to the end exclusive. If multiple payloads share a selected sidecar, both bounded deletion and open-ended Delete Recent stop before removing any files. The discard protects both the remaining rows and the rows awaiting commit. A recovery that committed but stopped before removing its sidecar can leave a saved recording with a `.row` file. The discard removes that sidecar even if a saved file in the deletion range has an older modification time. It keeps the saved file until commit. Before removing anything, the discard checks the selected files for immutable and append-only flags. A locked sidecar leaves its pending recording intact for a retry. If removing pending media or its sidecar fails, the transaction rolls back. An already absent file needs no further action. Only after the row deletion commits does the caller remove saved files in range.

Recovery that read a sidecar before waiting for the lock checks it again inside its transaction (#535). It skips a recording if deletion removed the sidecar.

## What it costs

The write lock covers the media scan. A missing media root counts as empty. A non-directory root or a failed directory or metadata read aborts the transaction before any pending files are removed. The scan skips links inside the media folder. If sidecars exist, deletion also checks the paths of saved recordings. A failed lock or an aborted SQL delete leaves the files intact and the caller reports failure. Retry the delete once the database is available. If the transaction fails after the discard, unsaved pending media can already be gone. Files for committed rows remain intact.

## Where to look

- `Sources/RecallStorage/RecallDatabase+Delete.swift`
- `Sources/RecallStorage/PendingMediaRows.swift`
- `Tests/RecallKitTests/DeletePendingMediaFirstTests.swift`
