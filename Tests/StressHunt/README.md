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
| `every <dir> <shim> [old-schema] [every=N]` | Runs one scripted session again and again, stopping it at each write in turn: killed, killed halfway through the write, or out of space for 1, 3, 12 or 60 writes. Checks what survived each time. |
| `storms <dir> <seconds>` | Two processes save, delete, index, sweep and clean up at once and are killed at random. Checks every confirmed save. |
| `deletes <dir> <clips>` | Times Delete, and counts failures, while recordings are being saved. |

To run any of these on a cloud Mac, use the test in `Tests/RecallKitTests/HuntStressTests.swift`. It prints results as `error: STRESS` lines, because the cloud job only keeps lines like that.

`full.c.txt` makes writes that grow a file fail with "no space left". Build it with `clang -dynamiclib -x c`, then set `DYLD_INSERT_LIBRARIES` and `HUNT_ROOT` (part of the data path). See the `num(...)` names in the file for the rest.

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
