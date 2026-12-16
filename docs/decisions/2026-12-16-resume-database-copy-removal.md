# Finish removing old database copies after a committed deletion

## The problem

An upgrade can leave an encrypted copy of the old database, including its journal and shared memory files. Delete Recent removes old copies because they can still contain deleted history. A process exit between the database commit and that cleanup used to leave those copies in place. Running the same deletion again could erase work recorded after the first request.

## The decision

Record each copy's identity inside the encrypted database transaction that deletes the rows. Use a small maintenance table, created on demand like the existing free page marker. This leaves the history format at version 10. If the transaction rolls back it gives no new authority to remove files.

After commit, or when the database opens again, finish the recorded work under a database write lock. Each part has its own temporary name. Claim the file without overwriting another entry, verify its identity again, remove it and synchronize the directory before retiring the corresponding job. Resume a partially finished job without replaying the time interval or sweeping for newly created copies.

An unreadable inventory records a warning. Only a subsequent explicit deletion can take a fresh inventory. Unexpected replacements, links and failed removals stay pending. Another deletion can still commit and clean independent files. The app and command line report incomplete cleanup. Pending removal holds update requests and a later database upgrade.

## Limits

Older executables cannot finish these jobs. Use a compatible recovery build that understands the same cleanup protocol and continues with the current database. Restoring a snapshot can revive deleted history and lose subsequent writes. This change covers database copies. It does not change recording, media retention, or remote deletion.
