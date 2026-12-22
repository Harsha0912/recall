# Stress program for a large, locked or full database

A throwaway tool. It is not part of Recall and should not be merged. All data is generated, and it refuses a folder whose path does not contain `recall-hunt-data`.

Build it with `swift build -c release -Xswiftc -enable-testing --product StressHunt`. Copy the binary and `SQLCipher.framework` from the products folder into one folder.

| Command | What it does |
|---|---|
| `gen <dir> 1100 1100` | Three years, 1.21 million moments, 2.6 GB. Takes about seven minutes. |
| `ops <dir>` | Times opening, searches, Timeline reads and storage totals. |
| `clean <dir> <text days>` | Runs Delete Last 10 Minutes and two cleanups while other threads save and read, and prints the longest wait. Work on a copy: `cp -Rc big big2`. |
| `work <dir>` and `check <dir> <log>` | Saves until killed, then checks every confirmed save. |
| `lock <dir> <seconds> <sql>` | Holds a lock from another process. |

`full.c` makes writes that grow a file fail with "no space left" while a flag file exists. Build it with `clang -dynamiclib`, then set `DYLD_INSERT_LIBRARIES`, `HUNT_FULL` (flag file) and `HUNT_ROOT` (part of the data path).

## The freeze, measured on 2,596 MB of generated history

| Step | Took | Longest wait to save, app connection | Longest wait to read the schema version |
|---|---|---|---|
| No cleanup | 3.0 s | 2 ms | 2 ms |
| Delete Last 10 Minutes, 36 moments | 14.5 s | 14.5 s | 14.5 s |
| Cleanup, 3,324 text records | 17.1 s | 7.2 s | 7.2 s |
| Cleanup, 1,650 text records | 9.2 s | 5.3 s | 5.9 s |

One run each, release build, on a Mac that was also compiling other work, so treat them as rough. Another process saving during the delete got "database is locked" twice.

Likely cause, from reading the code and not profiled: `purgeDeletedContent` runs `optimize` on both search indexes in one write while holding the database lock. Every reader and writer in the app shares that lock. The status writer reads the schema version on the main thread when local updates are enrolled, so that copy of the app could stop responding too.

The `optimize` is also what clears deleted words out of the index, so a faster version has to keep `SecureDeleteTests` and `PendingPurgeTests` passing.
