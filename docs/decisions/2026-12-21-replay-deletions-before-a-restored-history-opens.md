# Replay deletions before a restored history opens

A backup is a copy from an earlier moment. If someone deletes the last hour and then loses the Mac, that copy still has the hour. Restoring it must not bring the hour back.

## How it works

- Once a backup has been made or restored, `deleteRecords` saves a numbered record **in the same transaction** as the deletion. The menu and `recall delete` both go through it. A deletion that rolls back leaves no record, and a crash cannot separate the two.
- **A deletion is never refused because its record failed.** The record is undone, the deletion goes ahead, and the number of the last deletion still goes up. So Recall knows that one is missing. A backup is then due, `sendDeletions` says so with an error, and a restore stops if a later record shows the gap. The next finished backup leaves out what was deleted and clears it. After reading one damaged page, a database connection refuses every write until it is opened again. So Recall checks the backup tables on a connection of their own when it opens a history that has them, and never touches damaged ones on the main one. It checks twice, so one failed read doesn't count. Damage that happens while Recall runs is only seen after it restarts, and until then a deletion can fail. If the backup tables are too damaged to read, the deletion goes ahead too, and every backup after it fails with an error. Recall can't find the copy on Google Drive any more, so it can't remove it. `turnOffWithoutRemoving` still turns the backup off and leaves both the copy and the damaged tables alone. Turning it on again is refused until the database is repaired. Only if the number can't be saved while the tables can be read does the deletion fail with it, because then the database can't be written.
- Sound that a pause drops, and video that was discarded, may already be in a copy. Their record names only those files and a time range in the year 1, where nothing can be. A running backup goes on, because the rows hold no text, and the record is sent after it. If a pause cuts a clip, the record names the whole old clip, and the older part comes with the next backup. A restore before that has neither.
- The record holds the time range and every row the deletion removed that didn't start inside it. SQLite reports those rows while the deletion runs, through temporary triggers. So the record is what really went, not what the range suggests. A later rule that also removes moments, pins, transcripts, video or audio is covered without a change here. A rule that removes something else, such as single frames outside the range, or that rewrites a row without emptying it, has to add it to `DeletionWatch`. One example is a page that stays open. It is one row that keeps growing, and an older copy of it can end before the deleted range.
- A replay removes the range and those rows and nothing else. The range includes the times this Mac was idle, which are cut at its edges just as in a normal deletion. It does not run the deletion rules again. The restored history is an older one, so a rule could pick different rows there and remove something that was never deleted.
- Some pages are emptied instead of removed. Delete Recent does that when a page's older pictures stay: the row keeps the app and its times and loses its title, address, text, search entries and vectors. The record lists such a page in `emptied`, with its ID, its start time and its new end time, and nothing about what it said. A replay empties the same page in the same way, and only if the ID and the start time both match. A later deletion can keep an already emptied page that starts inside its range or exactly at its start. That page is listed as kept.
- A record without `emptied` counts as unreadable, so the restore stops. `emptied` came before any released Recall could write a record, so the version is still 1. From then on, anything that changes what a record holds has to raise the version, so that an older Recall stops too instead of missing it.
- Recordings of Recall's own windows are the one exception. Deleting a page also deletes every recording of a Recall window made since, because it may show that page. Cleanup removes those recordings early, so one can be gone from this Mac before the page is deleted and still be in the backup. The record can't list it. So a replay finds the earliest page, video, audio, speech or pin in the backup that the deletion removes, and also removes every such recording from then on. They are all older than the deletion, so the old Mac no longer has them either. If cleanup had already removed that earliest thing there, a replay can take a recording the old Mac kept. That errs on the side of deleting. A recording's picture goes with its text, even if cleanup had already removed that picture on the old Mac. No other history is affected.
- A page's end time can lie before its start, when the clock was moved back while it was open. So a replay removes every page that starts inside the range, whatever its end time says. The record lists the pages that start there and were kept, which is almost always none. In the opposite case, where the backup holds a later end time than the page had when the deletion ran, a replay can remove a page that was kept. That errs on the side of deleting.
- A long window can be saved in many parts, and Delete Recent removes only the parts that were still on screen. Each removed or emptied part is listed by itself, so a replay leaves the parts that had scrolled away.
- A failed Delete Recent leaves no record. Trying it again saves one record that ends when the person first clicked Delete, so a replay keeps what was recorded later. Newer recordings of Recall's own windows are listed one by one.
- Rows are matched by their own ID or file name. Pins, transcripts and frames only have a number, so their time has to match too.
- `HistoryBackup.sendDeletions` sends each record as a small sealed file, in order. It is much faster than a new copy, so the gap is short.
- Scrubbing deleted words from the file takes many short steps after the deletion is saved. Recall makes no copy for a backup until the last step is done. The record can be sent before that.
- A running backup stops if anything is deleted. It checks before every part and again before the manifest, because the copy it took still holds what was deleted. It tries to send the new record before it stops, and again before a finished backup returns.
- Deleting also removes a staging copy that a crashed backup left on this Mac, unless another backup is using that folder.
- Each manifest names the last deletion its copy already includes. A restore lists the store again after the download and reads the records. Then it checks that the backup it is using is still there. If another Mac has removed it, restore stops, because its records may be gone too. Otherwise it replays every later deletion in the staging folder, before any key or file is put in place. The words are scrubbed from the file too, not only hidden from search.
- History goes first and records go last. Within one line, a record leaves the store only after every older backup that this Mac finished, or may have finished, is gone. A new line does not carry this over, see below. A backup that is missing from the listing does not count as gone, because a folder or disk can come back. If it never does, the records stay. They are small, but every backup reads them again. Turning the backup off clears them. Until then `hasDeletionsWaitingForBackup` stays true, unless a new line starts and its last backup already covers them. The result of a deletion says that removal from the backup is pending.

## Deleting on a new Mac before its first backup

A restored history has its own line, but until its first backup finishes, the only full copy is the backup it came from. Each record also names that backup, in the file name and inside the file, for as long as it may still be there. Restoring the same backup again replays them. These files stay on the store for as long as that backup is there, also when this Mac turns its own backup off. Recall sends the waiting ones first, and again if something is deleted while it turns off. It can't do that when a data folder was moved after its own first backup, or for a deletion it couldn't record. The app says that a backup that is left can still hold something that was deleted here. If a record failed on the new Mac, its own next backup leaves that deletion out, but the backup it came from only shows the gap once a later record reaches it.

A history remembers only the backup it came from. After two restores in a row, the third Mac's deletions don't reach the first Mac's backup. Recall counts such backups at every run, and the app says that they can still hold what was deleted here.

Records for other backups are skipped without being opened, so one damaged file from another Mac cannot block a restore.

If a data folder was copied, both copies start with the same line. The copy starts a new one and takes only the waiting records that its last backup does not cover. The same happens when an older database is put back over the current one, which shows as records in the store that this database never made. A record that is already in the store and says something different is never overwritten.

A new line remembers one earlier backup. If two were left because removing the older one failed or the connection dropped before it, the older one stays in the store until someone removes it, and later deletions do not reach it.

A backup can finish uploading just before the connection drops, so this Mac never notes that it finished. Before a line is left, Recall looks for such a backup in the store and counts it. Later deletions then apply to it.

## When a deletion misses another backup

A deletion applies to the backup its history came from and to the backups that history made. It does not reach a backup it never knew about, because that one is another history. Until this history finishes its own backup, a restore may find only that other one, and then **what was deleted here comes back**. It happens when:

- the old Mac stays in use after a restore and backs up again
- two Macs were restored from one backup and the other one backs up first
- the old Mac backs up again after its data folder was copied
- an older database is put back over a newer one
- a restore skipped a newer backup that looked damaged, and it can be read the next time

The first backup on the new Mac makes sure a restore can find a copy without what was deleted. The app has to make it soon after a restore and say so until it is done. If the other history is still in the store, restore lists both and asks. Choosing the other one still brings back what was deleted only here.

Three rarer cases need a backup that disappears from the store and comes back, such as one on a disk that was unplugged. If it comes back, restoring it can bring deleted history back.

- **The backup a history was restored from** is out of sight while the new Mac makes its first backup. It looks the same as one the other Mac already removed, so Recall forgets it. Deletions made on the new Mac, before or after that first backup, do not reach it.
- **A backup that finished without this Mac noticing** is out of sight when a new line starts, after a move to another Mac. The new line does not know it, so later deletions do not reach it, and turning the backup off does not ask about it.
- **An older backup is out of sight when a new line starts,** after a restore or a move to another Mac. The new line remembers only the newest backup it saw finish and forgets the older one and the records kept for it. The old line's own records stay in the store, so restoring that backup still replays those. If the older backup is the only one in the store when it comes back, restore uses it without asking.

Until one of two Macs that share a backup makes a new one, a deletion on either Mac applies to that shared backup. Clearing one of them therefore also clears what a restore of the other would bring back. That errs on the side of deleting.

A restore that stopped after the database was in place keeps that database on the next try and only saves the missing keys. It does not read deletions sent in between from the old Mac. The same step serves a Mac that lost only its Keychain, where replaying another Mac's open-ended deletion could remove newer history. Just before the database goes in place, Recall notes the result in `restore-unfinished.json`, with the time the database file last changed. If that time still matches, the next try gives the same result as a restore that wasn't stopped, so the person still hears about missing words and deletions. The file goes once both keys are saved.

The store changes only when someone leaves a backup behind in another Google account and starts a new one. The old backup stays there with everything deleted since, and later deletions do not reach it. Records wait only while this Mac still knows about a finished backup in the first store, and they are sent only to the store in use.

## If a record cannot be read

Restore stops. It does not guess and it does not offer the history without the deletion. Numbers in a line have no gaps, so a missing record in the middle is noticed. A missing last record cannot be told apart from one that was never sent. The Mac that made a damaged record sends it again with its next deletion or backup. If that Mac is gone, the backup that needs the record cannot be restored.

## What it cannot do

**Something deleted while offline can come back if the Mac is lost before it reconnects.** The store never heard about it. The app has to say this where backup is turned on. The cases above are the other way it can happen.

Automatic cleanup is not recorded, whether it is by age or by the storage budget. That includes recordings of Recall's own windows. A restored history follows the same rules, but it can keep text longer when the new Mac has more room. A copy already removed from the store can remain for a while in the provider's own systems, encrypted.

## Where the records live

They sit next to the backup line, in a small table that the first backup or restore creates. A Mac that never uses backup keeps exactly the database it has, and an older Recall can still open one that did. A Recall from before the full backup, such as 1.0 RC4, does not record its deletions, so the backup keeps what it deleted until the next backup finishes. Nothing tells Recall that this happened, so that backup comes at its usual time, and a restore before it brings the deleted part back. A backup that is being sent while such a Recall deletes something still finishes, and the one after it leaves that out. 1.0.1 was the first release that records and sends them. The README says that going back to 1.0.1 or newer is fine with the backup on, so a change to the database layout, the backup or how deletions are recorded has to check that sentence.

Code: `Sources/RecallStorage/BackupDeletions.swift`, `DeletedRows.swift`, `BackupLine.swift`, `HistoryBackup.swift`, `HistoryRestore.swift`, `RecallDatabase+Delete.swift` and `EmptiedPage.swift`. Tests: `Tests/RecallStorageTests/BackupDeletionTests.swift` and `BackupEmptiedPageTests.swift`, and the restore tests in `Tests/RecallKitTests/DeleteRetryTests.swift` and `DeleteKeepsOtherPagesTests.swift`.
