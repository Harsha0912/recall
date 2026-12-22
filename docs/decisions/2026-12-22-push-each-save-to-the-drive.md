# Push each save to the drive

**Do not ship this branch.** It still turns on `synchronous = FULL`, whose cost isn't settled. The part that ships is `checkpoint_fullfsync` alone, on `fix/flush-each-journal-merge`.

## Problem

Recall never chose how carefully SQLite writes to the drive, so it used the default built into SQLCipher, which is `synchronous = NORMAL` for the journal. A save could still be on its way when Recall counted it as done, and merging the journal into the database did not wait for the drive either. If the Mac stopped suddenly, the last saves could be missing. The database itself could be damaged, which can cost the whole history.

## Decision

Every connection runs two settings:

- `synchronous = FULL`: a save is handed to the drive before it counts as saved.
- `checkpoint_fullfsync = ON`: when Recall merges the journal, about once per megabyte, it waits until the drive has really stored it.

`Database.init` is the only place that opens a database, so the app, the `recall` command and its helpers all get both. Nothing sets them back. They belong to the connection and are not stored in the file, so an older Recall opens the same history as before.

`checkpoint_fullfsync` only matters while a database uses a journal of this kind (WAL), as `recall.db` does. A backup copy doesn't. Making and restoring a safety copy already waits for the drive in its own way.

## What we measured

Made-up data on cloud Macs with macOS 26. Recall's database was on a small disk image. A process kept saving, was frozen, and what the drive held at that moment was opened and checked. 126 tries for each setting, on three Macs:

| Setting | Damaged | Nothing lost | Most saves lost in one try |
|---|---|---|---|
| Before | 35 | 1 | 134 |
| `checkpoint_fullfsync` only | 0 | 30 | 14 |
| Both | 0 | 123 | 1 |

A second copy of each try, taken from the image file, gave nearly the same result: 34, 0 and 0 damaged. In 76 of the "Before" tries every save was gone, so 134 depends on how long a try ran and is not a worst case.

In an earlier round of 24 tries, `FULL` alone was not enough: 10 copies were damaged.

The cost, before and with both. "Quiet" and "busy" are two different Macs, the second with other programs using the drive. The rows at normal pace are single runs of 14 minutes and about 250 saves. The rows for an hour played fast are averages of six runs each on the quiet Mac, and of two runs before and three with both on the busy one. "Longest" is the longest in any run.

| | Quiet, before | Quiet, both | Busy, before | Busy, both |
|---|---|---|---|---|
| CPU, hour played fast | 13.8 s | 13.9 s | 18.2 s | 19.1 s |
| CPU, normal pace | 9.4 s | 8.3 s | 4.7 s | 4.7 s |
| Written, normal pace | 21 MB | 37 MB | 9 MB | 37 MB |
| Typical save, hour played fast | 10 ms | 11 ms | 14 ms | 15 ms |
| 99th percentile of saves, hour played fast | 20 ms | 28 ms | 209 ms | 427 ms |
| 99th percentile of saves, normal pace | 56 ms | 202 ms | 331 ms | 356 ms |
| Longest save of a screen, hour played fast | 0.23 s | 0.23 s | 0.9 s | 1.2 s |
| Longest save of sound or video, hour played fast | 2 ms | 26 ms | 0.26 s | 1.3 s |
| Longest save of a screen, normal pace | 60 ms | 275 ms | 551 ms | 481 ms |
| Typical search, normal pace | 3 ms | 3 ms | 3 ms | 2 ms |
| 99th percentile of searches, normal pace | 10 ms | 43 ms | 322 ms | 213 ms |

- **Typical saves and searches take about the same time. The slowest saves take longer,** about twice as long on a busy drive. The longest wait, 1.3 s, is well under the 5 seconds a program waits for its turn to write.
- Single runs vary a lot. A "before" run at normal pace on another quiet Mac had a 99th percentile of 168 ms for saves and a longest save of 198 ms.
- No screen capture started more than a second late in the runs at normal pace.
- In a 10-hour day it writes roughly 0.7 to 1.2 GB more.

## Limits

- **No real power cut or system crash was tested.** The test is harsher than most real ones, because on a real Mac other apps also make the drive store its data. How often damage happens on a real Mac is not known.
- 0 of 126 still allows a damage rate of up to about 1 in 40 in this test.
- The last save can still be lost. `fullfsync` for every save would close that, but it took about 6 ms for each save instead of 0.3 ms and up to half a second, so we left it off.
- An external or network drive was not measured. It may take longer.
- A drive that says it has stored data when it has not can still lose or damage it.

## Where to look

- `Sources/RecallStorage/Database.swift`
- `Tests/RecallStorageTests/SaveReachesTheDriveTests.swift`
