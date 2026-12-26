# Back up the database in parts and restore only to an empty Mac

`HistoryBackup` copies the encrypted database, the settings and the locked keys to a `BackupStore`. `HistoryRestore` brings them back with only the store and the recovery code. The app uses Google Drive as the store. The tests also use a folder.

## Making a backup

- **The copy takes one short write lock.** Recall holds a write transaction while it clones `recall.db` and then `recall.db-wal`. Recording waits milliseconds and the clone itself needs almost no extra space. A disk that cannot clone is refused. A plain copy there would open and close the live database file, and closing it drops SQLite's own locks. The clone is then merged into one file, cleaned and checked page by page, so a damaged database never replaces a good backup. Cleaning does need space, as the note on turning the backup off explains.
- **The database stays encrypted all the way.** Each part is a slice of the cleaned SQLCipher file. It is already encrypted and authenticated with the database key.
- **A backup exists only when its manifest does.** The manifest goes last. It is sealed with a key made from the database key and holds the size and SHA-256 of every part, the schema version and `config.json`.
- **The old backup stays until the new one is proven.** A new listing must show every part at its full size. The manifest and the key file are read back and compared byte for byte. A damaged key file is replaced.
- **Settings are checked first.** Restore refuses settings it cannot read, so a typo in `config.json` stops the backup instead of making one that cannot be restored.
- **Never more than two at once.** Before sending anything, Recall removes its own earlier backups except the newest complete one. If none is complete, it keeps the last one that has a manifest. If none has one, it keeps the parts of the last backup it had finished until the new one is proven, in case the store left the manifest out of its list. If it cannot remove what has to go, it stops. Otherwise a connection that keeps dropping could fill the store and block every later backup. When it removes a backup, it also looks for its manifest by name and removes it, even if the listing left it out. Otherwise that manifest could come back later and look like a backup this Mac never made. A backup that may be whole and has no file in the listing stays written down, so it is still removed if it shows up again. Its number is written down too, and numbers only go up, so it can never pass for the newest one.
- **The manifest's header is authenticated too.** A flipped version byte counts as damage, not as a newer Recall. Later versions must keep this envelope for that to hold.

## How long a backup holds the database

This was read from the code, not measured. The live database is never locked while a copy is cleaned, checked, hashed or sent. These are all the times it is:

- **The clone.** One write transaction makes two file clones, lists the discarded videos and, for the safety copy, reserves a name. It happens once per backup, and twice for the first one. A clone copies no content, so the time doesn't grow with the text. Many pieces on the disk didn't slow it down either: a made-up 1 GB file in 65,000 pieces was cloned in 0.1 ms, five times in a row, on one Mac with a fast disk. A real database that is years old, and a slow external disk, were not timed.
- **The name of the safety copy.** One write transaction checks for a deletion and renames one file. Writing that to the disk comes after it.
- **The three tables.** The first backup adds them in one write transaction. Each backup then checks in a short one that the line belongs to this Mac. That asks macOS for the Mac's ID, which normally answers at once. Recall would wait up to 5 seconds for it.
- **Notes.** A backup writes down when it starts, sends its manifest and finishes, and what it no longer needs. Each is one small write.
- **Reads.** Before each part it reads its line, and the waiting deletions if something was deleted.

A write can wait up to 5 seconds for another program that is writing, like any other save. Saves on the same connection wait with it.

## One line per history

Files live under the key fingerprint and then under a random line ID, which is stored in the database. **By itself, Recall removes only backups it wrote down as its own before it started them.** The one exception is the backup a history was restored from, and only when a person asks for it, see below. So these never lose each other's history:

- two Macs with different keys
- an old and a new Mac that share keys after a restore
- two copies of one data folder, for example after Migration Assistant
- an empty database that Recall started after the real one disappeared

A copied folder also copies the line ID. The database therefore remembers which file on which Mac the line belongs to, as a hash of the Mac's ID and the file's own identity. A copy does not match, so it starts a new line. If the store holds a backup in this line that this database never made, it also starts a new line. That covers a disk that was rolled back.

A new line that continues another one remembers the backup it came from. It never removes that one by itself, because the old Mac may still be in use. It goes only when a person asks for it (`removeRestoredBackup`), after this Mac has a finished backup of its own. Until then what this Mac deletes is also recorded for that backup, so restoring it doesn't bring it back. The caller names the other backups in that line the person agreed to remove, finished and unfinished ones apart (`OtherBackups`). If there is any other, or an unfinished one has been finished since, nothing is removed. The database forgets the line only after the store lists none of its history or key files any more. Deletion records that protect another backup may stay.

When a code opens more than one line, restore does not choose. It lists them with their dates, and it says if one cannot be read.

The line and its deletions are three small tables, created by the first backup and not by a schema upgrade. A Mac that never makes a backup keeps exactly the database it has.

Before adding them, Recall always keeps an encrypted copy of the database, even an empty one, named and expired like the copies made before an upgrade. It is checked page by page. If the copy fails, no table is added and no backup is made. The files are cloned inside one write transaction that also reserves the name of the copy. The copy is then cleaned outside it and takes the name in a second transaction. A deletion in between removes the reserved name, and the copy is thrown away. A later deletion finds the copy and removes it.

## Restoring

- **Only to an empty history.** Restore stops if this Mac has other keys, media files or a database with anything in it. A journal without its database counts as history too, and it stays where it is. Recall never replaces a saved key, so a Mac that already recorded something must be cleared first.
- **Nothing is saved until everything is checked.** Parts go to a staging folder. Hashes, page checks, the schema and the settings all pass before anything moves.
- **Settings, database, media key, database key, in that order.** Recall refuses to open a database whose key is missing. So if a restore stops partway, Recall cannot start a new history on top of it. The next restore finds the finished database, saves the missing keys and keeps it.
- **The same step helps a Mac that lost only its Keychain.** Its own database is newer than any backup, so it is kept.

**The restored database gets the time of the restore as its creation date,** or the old one's if that is later and not later than the backup itself. Cleanup and Delete Recent use that date, or the time of the restore if it is later, to tell this history's recordings from those of [an earlier one](2026-12-22-keep-recordings-from-an-earlier-history.md). So cleanup keeps [recordings put back by hand](2026-12-25-keep-recordings-put-back-after-a-restore.md), and Delete Recent can remove them. The manifest carries the date in `began`. Versions before 1.0.10 gave the restored database that date, or the start of the first recording if it was missing. If the disk can't set a date, the restore goes on, and the file keeps the one it got during the download.

Settings that a restore replaces are kept beside the new ones, and a second try never overwrites the first copy.

Damage to the first page of the local database looks the same as a wrong key. A backup then says the key file does not match, and a restore says this Mac already has history. Both stop safely.

A crash after the settings are saved and before the database is in place leaves a Mac with settings and nothing else. If Recall is opened then, it makes new keys, and restore refuses until that empty history is cleared. Nothing is lost.

## When a restore fails

The Mac is as it was, or a second try finishes. Each case has a test:

| What goes wrong | Test |
|---|---|
| Wrong code, or no backup | `aWrongCodeOrNoBackupChangesNothing` |
| A file is missing, cut short or damaged | `everyDamagedOrMissingFileIsNoticedBeforeAnythingIsSaved` |
| A deletion record is missing or damaged | `aMissingOrDamagedDeletionRecordStopsTheRestore` |
| The backup is removed meanwhile | `aBackupRemovedWhileItsRecordsAreReadIsNotRestored` |
| A newer Recall made it | `aBackupFromANewerRecallAsksForAnUpdate` |
| The connection drops at any request | `aRestoreThatLosesTheConnectionChangesNothingAndCanRunAgain` |
| Too little room at the start | `aFullDiskStopsARestoreBeforeItDownloads` |
| The disk fills up, or Recall is killed, at any step | `aRestoreThatIsKilledOrRunsOutOfDiskFinishesOnTheNextTry` |
| The Keychain refuses a key | `aKeychainErrorPartwayNeverLetsRecallStartOver` |
| There is history, or there are other keys | `aMacWithHistoryOrOtherKeysIsNeverOverwritten` |
| Only a journal is left | `aLeftoverJournalIsKeptAndStopsTheRestore` |
| Recall is using the database | `aDatabaseSomeoneIsUsingIsNotReplaced` |
| The database here is damaged | `aDamagedLocalDatabaseIsNotBlamedOnTheBackup` |

## What it costs

One recovery code is meant for one set of keys. If someone locked two sets with the same code in one place, restore would show only the first. Recall always makes a new code, so this does not happen by itself.

Every backup sends the whole database again. Sending only changed parts can come later, since unchanged pages keep the same bytes. A line whose database is gone stays in the store until someone removes it.

Three things are not in the backup: video that Recall promised to keep on this Mac, recordings whose database row was still waiting to be saved, and the local server and AI app connections. Models download again. Video and audio files are not copied here. Their rows are, so files put back at the same path play again.

No backup or safety copy holds text that was deleted before it was made, not even in unused space. The note on turning the backup off explains how the copies are cleaned.

Code: `HistoryBackup.swift`, `HistoryRestore.swift`, `BackupLine.swift`, `BackupManifest.swift`, `BackupNames.swift`, `BackupStore.swift`, `BackupStaging.swift` and `RecallDatabase+BackupCopy.swift` in `Sources/RecallStorage`. Tests: `Tests/RecallStorageTests/HistoryBackupTests.swift`.
