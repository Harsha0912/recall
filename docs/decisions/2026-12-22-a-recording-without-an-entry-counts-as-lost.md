# A recording removed because it has no entry counts as lost

The media sweep removes a recording that no database row points at, once it is 15 minutes old. It keeps one that belongs to an earlier history or is still being saved. It said nothing about what it removed. If the database lost its newest rows, for example because the end of its journal was gone after a power cut, good recordings were removed and `recall status` showed no loss.

The sweep now adds each recording it removes this way to `media-lost.log`, the log that `recall status` already reports.

**One place counts.** A recording that is still on disk is counted when it is removed, not before. A damaged recording whose waiting note is given up, or a recording whose note could not be written, used to be counted at that moment and would now be counted twice. A recording that is already missing is still counted when its note is given up, and so is a damaged one from an earlier history, because the sweep keeps that file. The count can therefore appear one sweep later than before.

**Deletes are not losses.** Deleting, retention and the storage budget remove rows first and files after, sometimes seconds later. They now hold a shared lock, `media-removal.lock`, from before the rows go until the files are gone. A sweep reads the rows, then checks the lock, and leaves recordings without a row, and waiting notes it would give up, for the next sweep if a delete holds it. A delete that removed rows before the sweep read them either still holds the lock or has already removed its files. A delete that starts later still has its rows in what the sweep read. The sweep never waits while it holds the lock, and a delete that cannot take it goes on without it.

**The recording is still removed.** A row can be missing because the database lost it, because Recall ended between writing the file and adding the row, or because a delete was interrupted between removing the row and removing the file. All three look the same on disk, and a deleted recording must never come back. The status line names an interrupted delete as a possible cause for the same reason.
