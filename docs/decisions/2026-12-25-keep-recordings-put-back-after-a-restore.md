# Keep recordings put back after a restore

December 25, 2026

## Problem

After a restore from Back Up Everything, someone can put the old `media` folder back by hand, for example because some recordings don't play. What was recorded after the last backup isn't in the restored database. The restored database had the old history's creation date, so these files looked like leftovers of this history. The next cleanup deleted them, and they could be the only copies.

## Decision

**After a restore, a file that the database doesn't list and that is from before the restore belongs to an earlier history.** Recall already writes the time of the restore to `full-backup-source.json`. The later of that time and the database's creation date counts. As before, a file is older if its creation date, its last change or the day in its folder name is.

**The restored `recall.db` also gets the time of the restore as its creation date.** Versions before 1.0.10 know nothing of the rule above and go by that date alone. They clean up seconds after they open. If someone goes back to one of them, for example because an update has a problem, it still keeps the recordings from before the restore, if both Macs' clocks were right. The date is set before the restore notes which file its backups belong to, so the next backup goes on and doesn't start over. Setting it later, on a Mac that was restored before this change, would make the backup start over, so Recall leaves those alone.

Two more signs count only after a restore:

- **The day of the restore and the one after it.** A copy made without file dates looks new, and only its folder's day is left. Such a file is kept if its day isn't past the day 26 hours after the restore. That also covers an old Mac in another time zone.
- **When the file was put into its folder.** macOS remembers that. If it's more than 15 minutes after the file's own dates, someone probably put it there. So what the old Mac recorded after the restore stays too, if it's copied or moved with its dates.

A restore that was cut short and finished later counts from its end, so what the old Mac recorded in between stays.

If the file has no time or can't be decoded, its own last change counts. If Recall can't look at it at all, every unlisted recording is kept.

Such recordings are treated like all from an earlier history: Recall can't show them, they follow the time limits, don't count toward the storage limit, and Delete Recent removes them. Files that the database lists aren't affected.

What this Mac records more than about two days later and leaves behind is still cleaned up, unless someone puts it back from a copy.

Three things look at whether the history began with a restore:

- **The text about these recordings.** It leaves out the date and the reason, because neither fits after a restore.
- **The advice.** Settings and `recall status` otherwise suggest lowering the time limits for a moment to free the space. On a restored Mac that would also delete recordings that are only on Google Drive, so the advice is left out there.
- **The question before a cleanup when the date jumps.** It goes by the newest recording. Files put back by hand don't count for it after a restore, unless the database lists nothing at all from before the current date, not even text or a pin.

## The price

Recall can't tell a file put back by hand from one that was deleted here and is still there. So a file from before the restore stays, encrypted and out of search, until the time limit for sound or video, if

- Recall is stopped in the middle of a delete, after the rows are gone and before the file is. That includes recordings that were played from Google Drive.
- the file couldn't be removed, for example because it is locked. Delete Recent says so. Cleanup no longer tries again before the time limit.
- someone puts back a folder that was copied before they deleted something, for example from Time Machine. That also goes for recordings made after the restore, at any time, if they're copied with their dates.

Delete Recent removes such files if its time reaches back far enough. The menu reaches back 24 hours at most, `recall delete` 7 days.

What this Mac itself leaves behind in the first two days or so after the restore also stays until the time limit. If the clock was ahead during the restore, so does everything until that date. Database copies from before the restore stay for 30 days after it instead of 7. If the clock was ahead during the restore, that also goes for copies made until that date.

While the older setting **Keep old video and audio on Google Drive** is on, these files have no time limit. And if someone copies the whole data folder to another place, every file in it looks as if it was put there. What was unlisted then stays until the time limit too.

Losing the only copy of a recording would be worse than each of these. Marking the files that Recall downloads itself would make the first case go away for everyone who puts nothing back. That can come later.

## What can still be lost

- What the old Mac recorded more than about a day after the restore, if it's copied without file dates, if it's put back within 15 minutes of being recorded, or if this disk doesn't remember when a file was added.
- If the whole `media` folder, or a folder in it, is moved in one piece instead of copied, macOS doesn't note it for the files inside. What the old Mac recorded after the restore then isn't protected by it.
- Copies without file dates from the last days before the restore, if the clock was days behind then.
- What the old Mac recorded between two tries of a restore, if this Mac can't save the new time and nothing else protects the file.
- Versions before 1.0.10 don't have this change. Update before putting recordings back.
- If a version with this change has a problem, fix it in a newer version. Don't go back to a version before 1.0.10: the next points say what that can cost.
- Going back to a version before 1.0.10 still deletes them if the history was restored by one of those versions. If it was restored by a newer one, the older version keeps what is from before the restore, but not what the old Mac recorded after it, and not copies without file dates from the day of the restore. If the restore was finished on a second try and the first one had already put the database in place, the first one counts there.
- After going back, versions before 1.0.10 say that these recordings come from a lost database and suggest lowering the time limits to free the space, unless the older Google Drive setting is on. On a restored Mac that also deletes recordings that are only on Google Drive. Don't follow that advice there.
- If this version never checked the date after the restore, versions before 1.0.10 go by the recordings put back when they check the date. They may then clean up without asking first, although the last backup is old.
- After going back, a file that a cut-short delete left behind stays until the time limit there too, if the file or its day is from before the restore.
- Recordings that are dated after the restore because a clock was ahead, if the old history's date was later than its backup, or if the clock was put right between two tries of the restore.
- If the clock is set back while a restore finishes, Recall takes the history for one that began anew, not for a restored one. Then the two extra signs above don't count, and Settings and `recall status` give the advice about lower time limits again. The question before a cleanup when the date jumps then also goes by the files put back. Recordings dated before the restore stay.

Tests: `RecordingsPutBackTests.swift`, `FullBackupTests.swift`, `FullBackupRecordingsTests.swift` and `RestoredHistoryStartTests.swift`.
