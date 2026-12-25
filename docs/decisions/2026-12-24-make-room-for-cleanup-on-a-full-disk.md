# Make room for cleanup on a full disk

Deleting from the database needs a little free space first. On a completely full disk there is none, so cleanup failed at its first step and freed nothing, not even recordings that were past their date. Saving kept failing until the person freed space.

## What we chose

- **The normal cleanup is unchanged.** Only when it stops because the disk is full does Recall make room and run it once more. Any other error still ends it, as before.
- **Expired recordings go first.** Those of Recall's own windows lead, then the oldest. One goes alone, then up to 100 at a time. If the disk is full again, it goes back to one.
- **A file before its row, if it has to.** If the database can't delete even one recording, Recall deletes the file of the first one. That makes room, and then the row can go. It does this for at most 10 files in one cleanup. On a full disk image, macOS refused to rename a file or cut it to nothing, but it did delete one.
- **Then the whole cleanup runs again:** text, pins, leftover files and recordings from an earlier history.
- **The storage limit waits until the next normal cleanup.** It deletes recordings that aren't past their date. When a cleanup stopped on a full disk, the limit never ran before either.
- **Database copies from before an upgrade wait too.** With very little room, a later step can still fail without stopping the cleanup, and then the copy should be there. A cleanup that isn't stopped by the full disk treats them as before.

## What never goes first

- A recording that isn't past its own keep-until date.
- A recording that is kept only on this Mac.
- Recordings from an earlier history that this one doesn't list. They go by age in the second run, as in any cleanup.
- Anything else while the file of a recording of Recall's own window is there but can't be deleted.
- Anything while the older Google Drive setting is on. That cleanup fails as before.

What has expired is worked out by the same code as `recall retention run --dry-run`. If that reports an error, nothing goes first.

## What it costs

- If Recall stops between a file and its row, or the disk stays full, the row stays until the next cleanup. Until then that moment has no recording to play, unless Recall can still fetch it from the person's own backup. A backup can count it as missing for that long. If the person chooses a longer time in between, the row stays without its recording.
- If only something else has expired, such as text, a completely full disk still stops the cleanup. There is no recording to make room with.
- It needs a history that is already open. It doesn't help Recall open one on a full disk.
- If the recordings are on another disk than the database, or a local Time Machine snapshot still holds them, deleting their files may make no room. Then up to 10 expired files go in each cleanup, and the rest waits.
- What the first attempt already deleted isn't counted, and the summary says so. If the second run fails too, nothing is counted, and `recall status` shows the error.

## Where to look

- `Sources/RecallKit/RetentionJob+FullDisk.swift`
- `Sources/RecallKit/RetentionJob.swift` (`run`, `clean`)
- `Tests/RecallKitTests/FullDiskCleanupTests.swift`
