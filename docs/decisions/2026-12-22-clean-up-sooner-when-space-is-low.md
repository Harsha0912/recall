# Clean up sooner when space is low

Cleanup runs at launch and every 6 hours. On a disk that is filling up, recordings that are past their date could stay for up to 6 hours, until there was no room left to delete them from the database.

## What we chose

- When less than 5 GB is free, Recall starts an early cleanup right away, unless any cleanup started in the last hour. That is also where video recording stops, and both read the free space the same way.
- **An early cleanup deletes only these:** audio and video past their keep-until dates, database backups from an upgrade that are past theirs, and abandoned playback copies. The next regular cleanup would have deleted them too.
- **It never applies the storage limit.** On a low disk the limit deletes recordings that aren't past their date, up to [what was recorded since the last regular cleanup](2026-12-22-keep-history-when-the-disk-is-low.md). Another app can fill the disk for a few minutes, so that decision stays with the regular cleanup. An early one also leaves that cleanup's time and size alone, so nothing is counted twice or forgotten.
- **Nothing younger than the keep-until dates goes.** Recordings of Recall's own windows expire in half that time, so an early cleanup leaves them to the regular one until the full date has passed. Until then, such a recording can still show a video that the early cleanup just deleted, normally for less than 6 hours.
- **It leaves text and leftover files to the regular cleanup.** Text takes little space, and removing it updates both search indexes in full, which holds up saving and needs free space of its own.
- The regular cleanup keeps its own times, and always goes first when both are due.
- With Google Drive on, an early cleanup uploads and checks only expired recordings. A video or audio file that goes to Drive leaves this Mac only after its copy there has been checked.

## What people see

`recall status` shows the last regular cleanup, because that one covers everything. If the latest early cleanup failed, it shows that one instead. Settings > Storage warns that the disk is full if either of them ran out of space. An early cleanup that works doesn't clear a warning from a regular one, because it does less.

## What it costs

On a Mac that stays below 5 GB free, there are up to five more cleanups between two regular ones. One that finds nothing to delete looks up the expired recordings and changes nothing in the database.

## Where to look

- `Sources/RecallKit/EarlyCleanup.swift`
- `Sources/RecallKit/RetentionJob.swift` (`kind`)
- `Sources/RecallApp/AppDelegate+Actions.swift`
- `Tests/RecallKitTests/EarlyCleanupTests.swift`
