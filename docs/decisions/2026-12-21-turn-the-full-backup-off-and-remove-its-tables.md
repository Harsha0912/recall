# Turn the full backup off and remove its tables

Date: 2026-12-21

## Decision

Turning the full backup off removes the backup first and the three backup tables last. The tables go in one transaction. If anything fails or Recall stops halfway, the tables stay, and turning it off again finishes the job.

Recall removes every backup this database wrote down as its own. The one it was restored from belongs to another Mac and stays. It finds them by the random IDs in the database, so a lost or changed media key does not hide them. The database key must open this database. Afterwards it lists the store again and keeps the tables if any of those backups is still there.

A backup that is missing from the store is not the same as one that is gone. The disk may be unplugged. If Recall cannot find a backup it wrote down, it removes nothing, keeps the tables and says so. The person can connect the disk and try again, or choose to turn it off anyway. The app has to explain that a copy may still exist. It checks this at the start, and a disk that is unplugged before the last check counts as a failure, so the tables stay then too. If the disk is away from the start and the person turns it off anyway, that last check is skipped. Recall reports how many backups it can still see, so with the disk away it reports none, and the app must not read that as "nothing is left". Each removal is written to the disk before it counts.

The same question also comes up when nothing is left:

- a person removed this backup from another Mac that was restored from it
- a crash came after a whole backup was removed and before the tables were

Recall writes down when it is about to send a manifest. Recall never restores an upload without one. So an upload that never got that far raises no question if other files of this history can be seen in the store, and the next backup forgets it. Encrypted parts of an upload that stopped early can stay on a disk that was swapped for another one since. Recall never restores them either.

Turning it off anyway also drops deletions that were never sent. If the missing copy comes back and someone restores it, what was deleted since can return. A backup that Recall has already forgotten, as described in the note on deletions, does not raise the question.

If the store cannot be listed at all, turning off stops with that error and the tables stay. An online account that is closed for good would keep them, so the Drive part needs its own way to let go.

Turning off starts a new line only on a restored Mac, when it still has to send deletions for the backup it came from and the data folder was moved or an older database was put back. In the second case this Mac's own earlier backup stays and is counted with the others. If the data folder was copied or moved to another Mac, one thing is less sure: a backup this database started but never saw finish may since have been finished by the other Mac. If it has a manifest, it stays. If not, it is a leftover and goes. If the other Mac is still in use, it has no backup until its next one finishes.

The result is the number of backups still in the store, whole or not and whoever made them. Another Mac may have made one, or this Mac did before an older database was put back. The app has to say when it is not zero. `FullBackup.turnOff` also says how many of them may be from a history that was lost on this Mac, so the app doesn't say for sure that another Mac made them. Asking again after the backup is off counts them again.

The safety copy stays for its usual 7 days. Turning the backup on again makes a new one, and once the tables are in, the earlier one goes. A file attribute on the copy marks it as the backup's own. It holds the file's own number, so a copy of that file isn't marked. Copies from an upgrade have no mark and stay. An older Recall sees both as ordinary copies.

The app calls this from Settings, under Storage.

## A safety copy is whole before it gets its name

The copy is prepared in the backup's own temporary folder, cleaned and written to disk there. Only then does it get the name of a safety copy. Cleaning takes too long to keep other work waiting, so it happens outside the transaction that copies the files. That transaction reserves the name with an empty file. A deletion on another connection removes every file with such a name, so it also removes the empty one. Before the copy takes the name, a second transaction checks that the reserved file is still there and that no deletion is unfinished. Otherwise the copy is thrown away and the backup starts over later. A crash can leave the empty file behind, and the next backup removes it.

A deletion can remove the copy again before the tables are added. The transaction that adds them therefore checks that the same copy is still there, and that no unfinished deletion is about to remove it. Otherwise nothing is added and the backup starts over later. Only making a backup can add the tables. Sending deletions and turning off cannot.

A crash can leave the unfinished copy in the temporary folder. The next backup or manual deletion clears it. The app also has to clear it at launch before the backup can be turned on, because cleanup by age does not.

Before this, a crash could leave a database file without its journal under the name of a good copy.

## No copy holds what was deleted

A database file can still hold words that were deleted from it, in unused space from before Recall started wiping that, or in older parts of a search index. A plain copy of the file takes them along. So both the safety copy and the copy that is uploaded are cleaned first:

- Both search indexes are written again in full.
- The database is written to a new file, row by row, so nothing unused comes along.
- The new file is checked: every page is readable, nothing is unused, each index is in one piece and every table has as many rows as before.
- Videos that Recall has discarded but couldn't remove from the database yet are left out.

The person's own database is only read. If a check fails, that copy is thrown away and there is no new backup. The same goes when there isn't room: cleaning needs up to twice the size of the database for a while, and Recall also keeps 7 GB free, because video stops below 5 GB and only comes back at 6. The first backup needs room for three times the size, because its safety copy stays. Otherwise that copy could take the room the upload needs. The error says which of the two it was, for Settings to show.

The safety copy takes as much space as the database. Before, it shared its space with the original. So if the backup can't go on after the copy is made, for example because the store can't be reached, the copy is removed again. It is only removed when Recall can see that the backup tables were not added. If Recall quits at that moment, or the database is busy or too damaged to tell, the copy stays for its 7 days.

Cleaning takes a while, so it runs on a thread of its own. SQLite asks every 1,000 small steps whether the copy is still wanted, and a deletion or a cancel stops it there. A deletion shows by its pending note, for as long as its scrub takes, however many steps that has. After each part Recall also compares the number of the last deletion, in case a short one came and went. One check, `cipher_integrity_check`, can't be stopped partway. It reads the copy once from start to end. Until the stop, or if Recall quits, the unfinished copy in the temporary folder can still hold what was just deleted. It never gets the name of a safety copy and is never sent.

Neither the temporary folder nor the safety copy counts toward the storage limit, and their size is added back to the free space that the limit looks at. So a cleanup takes no more than it would without a backup.

An empty reserved name doesn't count as a database copy anywhere. Deleting and cleaning up still remove it.

## Tests

A separate process makes the backup and kills itself at each step of the safety copy, also halfway through cleaning it or the copy for the upload, inside the transaction that adds the tables, after it, and before every call to the store. The history must be unchanged each time, and the next backup must finish and restore. Turning off is tested the same way. A full disk halfway through cleaning either copy is simulated with a limit on file size.

Killing a process shows what an app crash does. It does not show what a power cut does.
