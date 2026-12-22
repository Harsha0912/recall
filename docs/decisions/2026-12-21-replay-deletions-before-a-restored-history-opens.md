# Replay deletions before a restored history opens

A backup is a copy from an earlier moment. If someone deletes the last hour and then loses the Mac, that copy still has the hour. Restoring it must not bring the hour back.

## How it works

- Once a backup has been made or restored, `deleteRecords` saves a numbered record **in the same transaction** as the deletion. The menu and `recall delete` both go through it. A deletion that rolls back leaves no record, and a crash cannot separate the two.
- The record holds the time range and the IDs of the moments that began before it. A page that stays open is one row that keeps growing. An older copy of that row can end before the deleted range, so the range alone would miss it.
- `HistoryBackup.sendDeletions` sends each record as a small sealed file, in order. It is much faster than a new copy, so the gap is short.
- A running backup stops if anything is deleted. It checks before every part and again before the manifest, because the copy it took still holds what was deleted. It tries to send the new record before it stops, and again before a finished backup returns.
- Deleting also removes a staging copy that a crashed backup left on this Mac, unless another backup is using that folder.
- Each manifest names the last deletion its copy already includes. A restore lists the store again after the download and reads the records. Then it checks that the backup it is using is still there. If another Mac has removed it, restore stops, because its records may be gone too. Otherwise it replays every later deletion in the staging folder, before any key or file is put in place. The words are scrubbed from the file too, not only hidden from search.
- History goes first and records go last. A record leaves the store only after every older backup in its line is gone. Until then `hasDeletionsWaitingForBackup` stays true, unless a new line starts and its last backup already covers them. The result of a deletion says that removal from the backup is pending.

## Deleting on a new Mac before its first backup

A restored history has its own line, but until its first backup finishes, the only full copy is the backup it came from. Each record made in that time also names that backup, in the file name and inside the file. Restoring the same backup again replays them. Records for other backups are skipped without being opened, so one damaged file from another Mac cannot block a restore.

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

The first backup on the new Mac closes this, so the app has to make it soon after a restore and say so until it is done.

Until one of two Macs that share a backup makes a new one, a deletion on either Mac applies to that shared backup. Clearing one of them therefore also clears what a restore of the other would bring back. That errs on the side of deleting.

A restore that stopped after the database was in place keeps that database on the next try and only saves the missing keys. It does not read deletions sent in between from the old Mac. The same step serves a Mac that lost only its Keychain, where replaying another Mac's open-ended deletion could remove newer history.

A finished backup in a second store also clears the waiting records for the first store. Nothing can change the store yet. When something can, it has to remove the old backup first.

## If a record cannot be read

Restore stops. It does not guess and it does not offer the history without the deletion. Numbers in a line have no gaps, so a missing record in the middle is noticed. A missing last record cannot be told apart from one that was never sent.

## What it cannot do

**Something deleted while offline can come back if the Mac is lost before it reconnects.** The store never heard about it. The app has to say this where backup is turned on. The cases above are the other way it can happen.

Automatic cleanup is not recorded, whether it is by age or by the storage budget. A restored history follows the same rules, but it can keep text longer when the new Mac has more room. A copy already removed from the store can remain for a while in the provider's own systems, encrypted.

## Where the records live

They sit next to the backup line, in a small table that the first backup or restore creates. A Mac that never uses backup keeps exactly the database it has, and an older Recall can still open one that did. An older Recall does not record its deletions, so the backup keeps what it deleted until the next backup finishes.

Code: `Sources/RecallStorage/BackupDeletions.swift`, `BackupLine.swift`, `HistoryBackup.swift`, `HistoryRestore.swift` and `RecallDatabase+Delete.swift`. Tests: `Tests/RecallStorageTests/BackupDeletionTests.swift`.
