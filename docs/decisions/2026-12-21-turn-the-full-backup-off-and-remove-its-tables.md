# Turn the full backup off and remove its tables

Date: 2026-12-21

## Decision

Turning the full backup off removes the backup first and the three backup tables last. The tables go in one transaction. If anything fails or Recall stops halfway, the tables stay, and turning it off again finishes the job.

Recall removes the backups this history made, and the one it was restored from. It lists the store again afterwards and keeps the tables if any of them are still there. The keys must open this database, so the wrong keys cannot drop the tables and leave the backup behind.

A backup this history does not know about stays. Another Mac may have made it, or this Mac did before an older database was put back. Recall counts those, so the app can say they are still there.

The safety copy stays for its usual 7 days. Turning the backup on again makes a new one.

Nothing in the app calls this yet.

## A safety copy is whole before it gets its name

The copy is now prepared in the backup's own temporary folder and written to disk there. Only then does it get the name of a safety copy. All of this happens in the same write transaction as before, so a deletion on another connection still sees the copy and removes it.

Before this, a crash could leave a database file without its journal under the name of a good copy.

## Tests

A separate process makes the backup and kills itself at each step of the safety copy, inside the transaction that adds the tables, after it, and before every call to the store. The history must be unchanged each time, and the next backup must finish and restore. Turning off is tested the same way.

Killing a process shows what an app crash does. It does not show what a power cut does.
