# Keep recordings put back after a restore

December 25, 2026

## Problem

After a restore from Back Up Everything, someone can put the old `media` folder back by hand, for example because some recordings don't play. What was recorded after the last backup isn't in the restored database. The restored database has the old history's creation date, so these files looked like leftovers of this history. The next cleanup deleted them, and they could be the only copies.

## Decision

**After a restore, a file that the database doesn't list and that is from before the restore belongs to an earlier history.** Recall already writes the time of the restore to `full-backup-source.json`. The later of that time and the database's creation date counts. As before, a file is older if its creation date, its last change or the day in its folder name is.

Two more signs count only after a restore:

- **The day of the restore and the one after it.** A copy made without file dates looks new, and only its folder's day is left. Such a file is kept if its day isn't past the day 26 hours after the restore. That also covers an old Mac in another time zone.
- **When the file was put into its folder.** macOS remembers that. If it's more than 15 minutes after the file's own dates, someone probably put it there. So what the old Mac recorded after the restore stays too, if it's copied or moved with its dates.

A restore that was cut short and finished later counts from its end, so what the old Mac recorded in between stays.

If the file has no time or can't be decoded, its own last change counts. If Recall can't look at it at all, every unlisted recording is kept.

Such recordings are treated like all from an earlier history: Recall can't show them, they follow the time limits, don't count toward the storage limit, and Delete Recent removes them. Files that the database lists aren't affected. The creation date that goes into the next backup doesn't change either.

What this Mac records more than about two days later and leaves behind is still cleaned up.

Three things look at whether the history began with a restore:

- **The text about these recordings.** It leaves out the date and the reason, because neither fits after a restore.
- **The advice.** Settings and `recall status` otherwise suggest lowering the time limits for a moment to free the space. On a restored Mac that would also delete recordings that are only on Google Drive, so the advice is left out there.
- **The question before a cleanup when the date jumps.** It goes by the newest recording. Files put back by hand don't count for it after a restore, unless the database lists nothing at all from before the current date, not even text or a pin.

## The price

Recall can't tell a file put back by hand from one that was deleted here and is still there. So a file from before the restore stays, encrypted and out of search, until the time limit for sound or video, if

- Recall is stopped in the middle of a delete, after the rows are gone and before the file is. That includes recordings that were played from Google Drive.
- the file couldn't be removed, for example because it is locked. Delete Recent says so. Cleanup no longer tries again before the time limit.
- someone puts back a folder that was copied before they deleted something, for example from Time Machine.

Delete Recent removes such files if its time reaches back far enough. It covers 7 days at most.

What this Mac itself leaves behind in the first two days or so after the restore also stays until the time limit. If the clock was ahead during the restore, so does everything until that date. Database copies from before the restore stay for 30 days after it instead of 7.

While the older setting **Keep old video and audio on Google Drive** is on, these files have no time limit. And if someone copies the whole data folder to another place, every file in it looks as if it was put there. What was unlisted then stays until the time limit too.

Losing the only copy of a recording would be worse than each of these. Marking the files that Recall downloads itself would make the first case go away for everyone who puts nothing back. That can come later.

## What can still be lost

- What the old Mac recorded more than about a day after the restore, if it's copied without file dates, if it's put back within 15 minutes of being recorded, or if this disk doesn't remember when a file was added.
- If the whole `media` folder, or a folder in it, is moved in one piece instead of copied, macOS doesn't note it for the files inside. What the old Mac recorded after the restore then isn't protected by it.
- Copies without file dates from the last days before the restore, if the clock was days behind then.
- What the old Mac recorded between two tries of a restore, if this Mac can't save the new time and nothing else protects the file.
- Versions up to 1.0.2 don't have this change. Update before putting recordings back.

Tests: `RecordingsPutBackTests.swift`, `FullBackupTests.swift` and `RestoredHistoryStartTests.swift`.
