# Lock a recording until it is saved

A saver writes the recording first and its database row, or a note for later, after that. The media sweep used the file's age to tell a save in progress from a leftover: 15 minutes, or 2 minutes for local-only video. If the Mac slept between the two steps, or the clock jumped ahead, a save in progress looked old. Another copy of Recall that swept first after waking could delete a good recording.

`EncryptedFileStore` now takes a file lock when it creates a new recording and keeps it through the rename. `UnsavedMedia` holds it until one of these happens:

- the row is committed
- the note is written, or writing it fails and the loss is logged
- the save deletes the file

The sweep still waits for the same ages. Before it removes an old file it tries to take the lock. If another save holds it, the file stays. If not, the sweep checks again for a note and a row while it holds the lock, then removes the file. Unfinished `.partial` files and local-only video follow the same rule.

A sweep can also land between creating the file and locking it. It then removes the new file, or holds its lock for a moment while it does. So after locking, the save checks that the file still exists. If it is gone, or the sweep has the lock, the save leaves that file and starts another under a new name, before anything is written. It never waits for the sweep, so a slow or stopped sweep in another copy cannot hold up a save. It tries five files at most and goes ahead with the last one, still trying to lock it.

We chose a lock over a longer age because no age is long enough for a Mac that sleeps for days. A lock does not depend on the clock and lasts through sleep. macOS releases it when the process ends, even after a crash, so real leftovers still go. Nothing new is stored on disk.

What it costs:

- Each save in progress keeps one file open, or two for local-only video.
- A leftover that cannot be opened stays, and the sweep reports an error, because its lock cannot be checked.
- If a new file cannot be locked, the save goes ahead without a lock, and the sweep goes by age for that file, as before.
- A copy of Recall from before this change ignores the lock.

`SleepDuringSaveTests.swift` passes the sweep a later time instead of waiting or changing the clock.
