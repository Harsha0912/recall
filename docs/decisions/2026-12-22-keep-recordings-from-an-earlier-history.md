# Keep recordings from an earlier history

## Problem

Cleanup deletes sound and video that no row in the database points at. If `recall.db` was missing, emptied or replaced by a new one, that was every recording. Opening Recall or choosing Retry built an empty history, and recordings older than 15 minutes were deleted seconds later.

It can happen when someone removes or moves `recall.db` to get past an error, when a tool or a disk problem empties it, or when only part of the data folder is copied to another Mac.

## Decision

**A file is a leftover only if this history already existed when it was made.** macOS keeps a creation date for `recall.db`, so nothing new is stored. After a restore, its time counts if it is later. When Recall builds its tables in a file that was empty, it sets that date to now, or to just after the newest recording or database copy in the folder if the Mac's clock is behind.

A recording counts as older if its creation date, its last change or the day in its folder name is before that date. When these disagree, Recall keeps the file.

A check for "the database lists no recordings" is not enough. One new recording would switch it off, and it can't tell a lost history from one where everything was deleted on purpose.

A history restored from a full backup is a new file with old recordings in it. So the restore gives it [the creation date the old one had](2026-12-21-back-up-the-database-in-parts-and-restore-only-to-an-empty-mac.md). That date alone isn't enough: someone may put the old recordings back by hand, and the backup doesn't know the ones made after it. So for these files the restore counts as the beginning, see [the note on them](2026-12-25-keep-recordings-put-back-after-a-restore.md).

After deleting everything on purpose, files that could not be removed are newer than the database, so they still go. On a restored Mac that holds only for what it recorded more than about two days later.

What happens to the older recordings:

- They are never treated as leftovers.
- They follow the time limits for sound and video. With Google Drive on they stay, because Recall can't tell which ones were uploaded.
- Delete Recent removes the ones from the chosen time, says how many, and queues their copies on Google Drive for removal. It goes by when the file was made. If the file was made more than 26 hours after its folder's day ended, it was copied, and the folder's day counts instead.
- They don't count toward the storage limit or its growth, so new recordings aren't deleted to make room for them. Recall measures its files and picks these out in the same pass, so a folder that can't be read is left out of both. Settings (Storage and Status) and `recall status` say how much space they use.
- Database copies made before the new history began stay for 30 days instead of 7, because one may be the only copy of the text. That holds even when no older recordings are found, for example on a drive that is not connected. They don't count toward the storage limit then. Delete Recent still removes them.
- They don't stop Recall from starting again by itself. A history that was replaced while Recall was waiting still does.
- The menu says it for 7 days, and Settings and `recall status` for as long as they are there.

If the history disappears while Recall opens or upgrades it, Recall stops instead of building an empty one, and an emptied file is never copied as if it were a history. `recall delete` does nothing when the database is empty, because it would also remove the copies from before an upgrade, and one may be the last good history.

## Limits

- An older copy of `recall.db` put back by hand keeps its old creation date. Recordings made since that copy are then leftovers and are deleted, as the README says about restoring a copy. On a restored Mac, those from before the restore stay.
- Right after the folder was copied without its file dates, Delete Recent can't tell the recordings of the last two days or so apart. It then deletes all of them, even for the last 5 minutes.
- If a recording or a database copy was made while the Mac's clock was far ahead, the new history gets that late date. The menu warning and the database copies then stay longer.
- On a drive that can't set a file's creation date, Recall may not start a new history while there are recordings. Nothing is deleted then.
- They still fill the disk. When little space is left, Recall stops growing, and that can come sooner because of them. A cleanup then deletes about as much old history as Recall added since the last one.
- When the clock is far ahead, cleanup waits or asks first, for these recordings too: see `2026-12-22-keep-recordings-when-the-date-jumps.md`. A wrong clock can still cost recordings in another way. Recordings made while it was far behind look old once it is put right. A clock more than 30 days ahead also ends the protection of the database copies.
- If the sound or video folder is a link to another place, Recall counts only the files its history lists there. It doesn't list or delete any others, because they may not be Recall's.
- If a folder can't be read, Recall doesn't mention the older recordings in it until it can.
- With Google Drive on, only Delete Recent or `recall delete` frees their space, and only for the last 7 days.
- Recall can't show these recordings or add them to the new history.

## Where to look

- `Sources/RecallStorage/EarlierHistory.swift`
- `Sources/RecallStorage/MediaSweep.swift`
- `Tests/RecallKitTests/LostHistoryCleanupTests.swift`
