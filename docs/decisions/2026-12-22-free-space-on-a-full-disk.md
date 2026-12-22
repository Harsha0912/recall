# Let cleanup free space on a full disk

Deleting from the database needs a little free space first. On a completely full disk there is none, so the cleanup failed at its first step and freed nothing, not even recordings that were past their date. It deleted old audio, video and text in one transaction, so one failure stopped everything after it.

## What we chose

- **Files that need no database change go first:** upgrade backups past their date and abandoned playback copies.
- **Each part runs by itself.** Audio and video, then text, then leftover files, then the storage limit. If one part fails, the others still run. The storage limit is the exception: it needs the first two to have worked.
- **Small steps.** The oldest recording goes alone, then up to 100 at a time. If the disk is full, cleanup goes back to one. Old text goes in one step, and in steps of about 20 records if the disk is full. Before each of those is saved, Recall notes that both search indexes still have to be rewritten. If it can't write that note, the step is undone and the text stays.
- **If the disk is too full to delete even one recording,** cleanup deletes the oldest one's file first. That makes room, and then the database can be changed. It stops as soon as a deletion works, and does this for at most 10 files in one run. Deleting is the only way: on a full disk image, macOS refused to rename a file or cut it to nothing, but it did delete one.
- **A failure is shown.** Settings > Storage says so when the disk is full. `recall status` and the log give the reason for a failed deletion, and `recall retention run` exits with an error. If only the scrub afterwards fails, `recall status` says that one is pending, and Recall tries again.

## When a file may be deleted first

Every one of these must be true:

- The database says that the disk is full. No other error counts.
- The recording is past its own keep-until date. The storage limit never deletes a file first.
- Google Drive is off, because a copy may still have to be uploaded.
- The recording isn't one that is kept only on this Mac.

Recall leaves a hidden, empty note with the recording's name. If it stops before the row is deleted, the next regular cleanup sees the note and removes the row, even if you have since chosen to keep recordings longer, because the recording is already gone. The note is written before the file is deleted if there is room, and straight afterwards if there isn't. If Recall stops between those two, the row stays until it expires, and that moment says its recording is no longer available. If the note is there but so is the file, the note goes and the recording stays.

## What the storage limit does after a failure

If expired audio, video or text couldn't all be removed from the database, the storage limit waits until the next regular cleanup. With Google Drive on, only a text failure does this, because audio and video files then leave through Drive. It works out what to delete from what Recall uses, and leftovers from a failed step would make that too high, so it could delete recordings that a working cleanup would have kept. Upgrade backups that aren't past their date yet wait too, because only the limit removes those early. What was recorded since the last cleanup that reached the limit still counts the next time. We first tried subtracting the leftovers. There were too many parts to get exactly right, and a cleanup that failed there never reached the limit before either.

## Copies of Recall's own windows

A recording of a Recall window can show older text, so it must not outlive that text. When old text is deleted in small steps, these copies and their video go first, in one transaction. If that fails, for example because there are too many copies for the space left, the text stays too and the next cleanup tries again. Their pictures still expire in half the time of other video, as before.

## What stays the same

What counts as expired, the storage limit and its size, and the times that the regular cleanup runs. [Cleaning up sooner when space is low](2026-12-22-clean-up-sooner-when-space-is-low.md) adds early ones. On a full disk the automatic limit [keeps the history that is already there](2026-12-22-keep-history-when-the-disk-is-low.md) and deletes at most as much as was recorded since the last cleanup, also when an expired file had to go first. No table, column, index or stored format changes.

## Where to look

- `Sources/RecallKit/RetentionJob.swift`
- `Sources/RecallKit/RetentionJob+Expired.swift`
- `Sources/RecallStorage/ReleasedMedia.swift`
- `Sources/RecallStorage/MediaSweep.swift`
- `Tests/RecallKitTests/CleanupOnAFullDiskTests.swift`
