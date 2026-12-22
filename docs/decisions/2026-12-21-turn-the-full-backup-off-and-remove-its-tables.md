# Turn the full backup off and remove its tables

Date: 2026-12-21

## Decision

Turning the full backup off removes the backup first and the three backup tables last. The tables go in one transaction. If anything fails or Recall stops halfway, the tables stay, and turning it off again finishes the job.

Recall removes every backup this database wrote down as its own, and the one it was restored from. It finds them by the random IDs in the database, so a lost or changed media key does not hide them. The database key must open this database. Afterwards it lists the store again and keeps the tables if any of those backups is still there.

A backup that is missing from the store is not the same as one that is gone. The disk may be unplugged. If Recall cannot find a backup it wrote down, or the one it was restored from, it removes nothing, keeps the tables and says so. The person can connect the disk and try again, or choose to turn it off anyway. The app has to explain that a copy may still exist. It checks this at the start, and a disk that is unplugged before the last check counts as a failure, so the tables stay then too. If the disk is away from the start and the person turns it off anyway, that last check is skipped. Recall reports how many backups it can still see, so with the disk away it reports none, and the app must not read that as "nothing is left". Each removal is written to the disk before it counts.

The same question also comes up when nothing is left:

- another Mac that shares this history has made its own backup and removed this one, as after a move to a new Mac
- a crash came after a whole backup was removed and before the tables were

Recall writes down when it is about to send a manifest. Without one, an upload can never be restored. So an upload that never got that far raises no question if other files of this history can be seen in the store, and the next backup forgets it. Encrypted parts of an upload that stopped early can stay on a disk that was swapped for another one since. They can never be restored.

Turning it off anyway also drops deletions that were never sent. If the missing copy comes back and someone restores it, what was deleted since can return. A backup that Recall has already forgotten, as described in the note on deletions, does not raise the question.

If the store cannot be listed at all, turning off stops with that error and the tables stay. An online account that is closed for good would keep them, so the Drive part needs its own way to let go.

Turning off never starts a new line. If the data folder was copied or moved to another Mac, one thing is less sure: a backup this database started but never saw finish may since have been finished by the other Mac. If it has a manifest, it stays. If not, it is a leftover and goes. If the other Mac is still in use, it has no backup until its next one finishes.

The result is the number of backups still in the store, whole or not and whoever made them. Another Mac may have made one, or this Mac did before an older database was put back. The app has to say when it is not zero. Asking again after the backup is off counts them again.

The safety copy stays for its usual 7 days. Turning the backup on again makes a new one.

The app calls this from Settings, under Storage.

## A safety copy is whole before it gets its name

The copy is now prepared in the backup's own temporary folder and written to disk there. Only then does it get the name of a safety copy. All of this happens in the same write transaction as before, so a deletion on another connection still sees the copy and removes it.

A deletion can remove the copy again before the tables are added. The transaction that adds them therefore checks that the same copy is still there, and that no unfinished deletion is about to remove it. Otherwise nothing is added and the backup starts over later. Only making a backup can add the tables. Sending deletions and turning off cannot.

A crash can leave the unfinished copy in the temporary folder. The next backup or manual deletion clears it. The app also has to clear it at launch before the backup can be turned on, because cleanup by age does not.

Before this, a crash could leave a database file without its journal under the name of a good copy.

## Tests

A separate process makes the backup and kills itself at each step of the safety copy, inside the transaction that adds the tables, after it, and before every call to the store. The history must be unchanged each time, and the next backup must finish and restore. Turning off is tested the same way.

Killing a process shows what an app crash does. It does not show what a power cut does.
