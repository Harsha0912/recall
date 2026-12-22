# Back up the database in parts and restore only to an empty Mac

`HistoryBackup` copies the encrypted database, the settings and the locked keys to a `BackupStore`. `HistoryRestore` brings them back with only the store and the recovery code. There are two stores: Google Drive, and a folder that the tests use. Nothing in the app or the command line calls any of this yet.

## Making a backup

- **The copy takes one short write lock.** Recall holds a write transaction while it clones `recall.db` and then `recall.db-wal`. Recording waits milliseconds and the clone needs almost no extra space. A disk that cannot clone is refused. A plain copy there would open and close the live database file, and closing it drops SQLite's own locks. The clone is then merged into one file and checked page by page, so a damaged database never replaces a good backup.
- **The database goes as it is.** Each part is a slice of the SQLCipher file. It is already encrypted and authenticated with the database key.
- **A backup exists only when its manifest does.** The manifest goes last. It is sealed with a key made from the database key and holds the size and SHA-256 of every part, the schema version and `config.json`.
- **The old backup stays until the new one is proven.** A new listing must show every part at its full size. The manifest and the key file are read back and compared byte for byte. A damaged key file is replaced.
- **Settings are checked first.** Restore refuses settings it cannot read, so a typo in `config.json` stops the backup instead of making one that cannot be restored.
- **Never more than two at once.** Before sending anything, Recall removes its own earlier backups except the newest complete one. If none is complete, it keeps the last one that has a manifest. If it cannot remove them, it stops. Otherwise a connection that keeps dropping could fill the store and block every later backup. A backup that is missing from the listing stays written down, so it is still removed if it shows up again. Its number is written down too, and numbers only go up, so it can never pass for the newest one.
- **The manifest's header is authenticated too.** A flipped version byte counts as damage, not as a newer Recall. Later versions must keep this envelope for that to hold.

## One line per history

Files live under the key fingerprint and then under a random line ID, which is stored in the database. **Recall removes backups it wrote down as its own before it started them, and the one backup its history came from.** Everything in that one is already in the new copy. So these never lose each other's history:

- two Macs with different keys
- an old and a new Mac that share keys after a restore
- two copies of one data folder, for example after Migration Assistant
- an empty database that Recall started after the real one disappeared

A copied folder also copies the line ID. The database therefore remembers which file on which Mac the line belongs to, as a hash of the Mac's ID and the file's own identity. A copy does not match, so it starts a new line. If the store holds a backup in this line that this database never made, it also starts a new line. That covers a disk that was rolled back.

A new line that continues another one remembers the backup it came from. Its first finished backup removes that one backup, even if the new history was cleared in between. Keeping it would keep history that someone deleted. If the other Mac has made a newer one since, or is making one now, that stays. If the other Mac is still in use but has not backed up since, it has no backup until its next one finishes.

When a code opens more than one line, restore does not choose. It lists them with their dates, and it says if one cannot be read.

The line and its deletions are three small tables, created by the first backup and not by a schema upgrade. A Mac that never makes a backup keeps exactly the database it has.

Before adding them, Recall always keeps an encrypted copy of the database, even an empty one, named and expired like the copies made before an upgrade. It is checked page by page. If the copy fails, no table is added and no backup is made. The copy is made and settled inside one write transaction, so any later deletion finds it, recognizes it and removes it.

## Restoring

- **Only to an empty history.** Restore stops if this Mac has other keys, media files or a database with anything in it. Recall never replaces a saved key, so a Mac that already recorded something must be cleared first.
- **Nothing is saved until everything is checked.** Parts go to a staging folder. Hashes, page checks, the schema and the settings all pass before anything moves.
- **Settings, database, media key, database key, in that order.** Recall refuses to open a database whose key is missing. So if a restore stops partway, Recall cannot start a new history on top of it. The next restore finds the finished database, saves the missing keys and keeps it.
- **The same step helps a Mac that lost only its Keychain.** Its own database is newer than any backup, so it is kept.

Settings that a restore replaces are kept beside the new ones, and a second try never overwrites the first copy.

Damage to the first page of the local database looks the same as a wrong key. A backup then says the key file does not match, and a restore says this Mac already has history. Both stop safely.

A crash after the settings are saved and before the database is in place leaves a Mac with settings and nothing else. If Recall is opened then, it makes new keys, and restore refuses until that empty history is cleared. Nothing is lost.

## What it costs

One recovery code is meant for one set of keys. If someone locked two sets with the same code in one place, restore would show only the first. Recall always makes a new code, so this does not happen by itself.

Every backup sends the whole database again. Sending only changed parts can come later, since unchanged pages keep the same bytes. A line whose database is gone stays in the store until someone removes it.

Three things are not in the backup: video that Recall promised to keep on this Mac, recordings whose database row was still waiting to be saved, and the local server and AI app connections. Models download again. Video and audio files are not copied here. Their rows are, so files put back at the same path play again.

A copy can still hold text deleted long ago in the free space of a database that never finished its one-time scrub. It is encrypted, search cannot see it, and the scrub runs again after a restore.

Code: `HistoryBackup.swift`, `HistoryRestore.swift`, `BackupLine.swift`, `BackupManifest.swift`, `BackupNames.swift`, `BackupStore.swift`, `BackupStaging.swift` and `RecallDatabase+BackupCopy.swift` in `Sources/RecallStorage`. Tests: `Tests/RecallStorageTests/HistoryBackupTests.swift`.
