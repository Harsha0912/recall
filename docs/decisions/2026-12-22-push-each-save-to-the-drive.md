# Push each save to the drive

## Problem

Recall never chose how carefully SQLite writes to the drive, so it used the library's default for the WAL. A save could still be on its way when Recall counted it as done, and merging the journal into the database did not wait for the drive either. If the Mac stopped suddenly, the last saves could be missing. The database itself could be damaged, which can cost the whole history.

## Decision

Every connection runs two settings:

- `synchronous = FULL`: a save is handed to the drive before it counts as saved.
- `checkpoint_fullfsync = ON`: when Recall merges the journal, about once per megabyte, it waits until the drive has really stored it.

`Database.init` is the only place that opens a database, so the app, the `recall` command and its helpers all get both. Nothing sets them back. They belong to the connection and are not stored in the file, so an older Recall opens the same history as before.

## What we measured

Made-up data on cloud Macs with macOS 26. Recall's database was on a small disk image. A process kept saving, was frozen, and a copy of the image was opened and checked. 126 tries for each setting, on three Macs:

| Setting | Damaged | Nothing lost | Most saves lost in one try |
|---|---|---|---|
| Before | 35 | 1 | 134 |
| `checkpoint_fullfsync` only | 0 | 30 | 14 |
| Both | 0 | 123 | 1 |

In an earlier round of 24 tries, `FULL` alone was not enough: 10 copies were damaged.

The cost, one Mac at a time, before and with both. The rows at normal pace are single runs of about 250 saves:

| | Before | Both |
|---|---|---|
| Written in 14 minutes at normal pace, quiet drive | 21 MB | 37 MB |
| CPU for a recorded hour played fast, quiet drive | 13.8 s | 13.9 s |
| The same on a busy drive | 18.2 s | 19.1 s |
| 99th percentile of saves, normal pace, quiet drive | 56 ms | 202 ms |
| 99th percentile of saves, normal pace, busy drive | 331 ms | 356 ms |
| Longest save, hour played fast, busy drive | 0.9 s | 1.2 s |
| Reads more than a second late | 0 | 0 |

Typical saves and searches took about the same time. In a 10-hour day it comes to roughly 0.7 to 0.8 GB more written.

## Limits

- **No real power cut or system crash was tested.** The test is harsher than most real ones, because on a real Mac other apps also make the drive store its data. How often damage happens on a real Mac is not known.
- 0 of 126 still allows a damage rate of up to about 1 in 40 in this test.
- The last save can still be lost. `fullfsync` for every save would close that, but it took about 6 ms for each save instead of 0.3 ms and up to half a second, so we left it off.
- A drive that says it has stored data when it has not can still lose or damage it.

## Where to look

- `Sources/RecallStorage/Database.swift`
- `Tests/RecallStorageTests/SaveReachesTheDriveTests.swift`
