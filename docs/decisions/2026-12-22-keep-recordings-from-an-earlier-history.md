# Keep recordings from an earlier history

## Problem

Cleanup deletes sound and video that no row in the database points at. If `recall.db` was missing, emptied or replaced by a new one, that was every recording. Opening Recall or choosing Retry built an empty history, and recordings older than 15 minutes were deleted seconds later.

It can happen when someone removes or moves `recall.db` to get past an error, when a tool or a disk problem empties it, or when only part of the data folder is copied to another Mac.

## Decision

**A file is a leftover only if this history already existed when it was made.** macOS keeps a creation date for `recall.db`, so nothing new is stored. When Recall builds its tables in a file that was empty, it sets that date to now, or to just after the newest recording in the folder if the Mac's clock is behind.

A recording counts as older if its creation date, its last change or the day in its folder name is before that date. When these disagree, Recall keeps the file.

A check for "the database lists no recordings" is not enough. One new recording would switch it off, and it can't tell a lost history from one where everything was deleted on purpose.

After deleting everything on purpose, files that could not be removed are newer than the database, so they still go.

What happens to the older recordings:

- They are never treated as leftovers.
- They follow the time limits for sound and video. With Google Drive on they stay, because Recall can't tell which ones were uploaded.
- Delete Recent removes the ones from the chosen time, says how many, and queues their copies on Google Drive for removal. It goes by when the file was made. If the file was made more than 26 hours after its folder's day ended, it was copied, and the folder's day counts instead.
- They don't count toward the storage limit, so new recordings aren't deleted to make room for them.
- While there are any, Recall keeps the database copies from before an upgrade for 30 days instead of 7, because one may be the only copy of the text. They don't count toward the storage limit then. Delete Recent still removes them.
- They don't stop Recall from starting again by itself. A history that was replaced while Recall was waiting still does.
- The menu says it for 7 days, and Settings and `recall status` for as long as they are there.

If the history disappears while Recall opens or upgrades it, Recall stops instead of building an empty one, and an emptied file is never copied as if it were a history. `recall delete` does nothing when the database is empty, because it would also remove the copies from before an upgrade, and one may be the last good history.

## Limits

- An older copy of `recall.db` put back by hand keeps its old creation date. Recordings made since that copy are then leftovers and are deleted, as the README says about restoring a copy.
- If the data folder was copied in a way that gives `recall.db` a new date, real leftovers from before the copy stay until their time limit, and Recall says how many. The same goes for a later delete that can't remove such a file.
- If Recall stops in the middle of Delete Recent, older recordings it had not reached yet stay. Deleting the same time again removes them.
- Right after the folder was copied without its file dates, Delete Recent can't tell the recordings of the last two days or so apart. It then deletes all of them, even for the last 5 minutes.
- If a recording was made while the Mac's clock was far ahead, the new history gets that late date. The menu warning and the database copies then stay longer.
- On a drive that can't set a file's creation date, Recall may not start a new history while there are recordings. Nothing is deleted then.
- Recall can't show these recordings or add them to the new history.

## Where to look

- `Sources/RecallStorage/EarlierHistory.swift`
- `Sources/RecallStorage/MediaSweep.swift`
- `Tests/RecallKitTests/LostHistoryCleanupTests.swift`
