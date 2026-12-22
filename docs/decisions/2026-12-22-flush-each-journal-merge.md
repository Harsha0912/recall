# Wait for the drive at each journal merge

## Problem

SQLite first writes each save to a journal, and merges the journal into the database about once per megabyte. Recall asked macOS to write the merged pages out, but macOS can report that as done while the drive still holds them in its own memory. If the Mac stopped at that moment, the database could be left half merged. That can damage the whole history, not only the last saves.

## Decision

Every connection runs `PRAGMA checkpoint_fullfsync = ON`. At each merge SQLite now waits until the drive has really stored the journal, and then the merged pages.

`Database.init` is the only place that opens a database, so the app, the `recall` command and its helpers all get it. A Recall program started before the update keeps the old behavior until it is closed. The setting belongs to the connection and is not stored in the file, so an older Recall opens the same history as before. It only matters while a database uses this kind of journal (WAL), as `recall.db` does.

**The last few saves can still be lost in a sudden stop, as before.** In the test below, adding `synchronous = FULL` closed most of that gap. It costs more, so it is a separate decision.

## What we measured

Made-up data on cloud Macs with macOS 26. Recall's database was on a small disk image. A process kept saving, was frozen, and what the drive held at that moment was opened and checked. 126 tries for each setting, on three Macs:

| | Damaged | Nothing lost | Most saves lost in one try |
|---|---|---|---|
| Before | 35 | 1 | 134 |
| With this setting | 0 | 30 | 14 |

A second copy of each try, taken from the image file, gave nearly the same result: 34 and 0 damaged. In 76 of the "Before" tries every save was gone, so 134 depends on how long a try ran and is not a worst case.

The cost of a recorded hour played fast. The tries above, this table and the runs at normal pace were measured before deletes and cleanups began to work in small steps. "Quiet" and "busy" are two different Macs, the second with other programs using the drive. The numbers are averages of six runs each on the quiet Mac, and of two runs before and three after on the busy one. "Longest" is the longest in any run.

| | Quiet, before | Quiet, after | Busy, before | Busy, after |
|---|---|---|---|---|
| CPU | 13.8 s | 13.8 s | 18.2 s | 18.6 s |
| Written | 131 MB | 130 MB | 114 MB | 110 MB |
| Typical save | 10 ms | 11 ms | 14 ms | 14 ms |
| Average save | 11 ms | 12 ms | 20 ms | 35 ms |
| 95th percentile of saves | 18 ms | 21 ms | 29 ms | 201 ms |
| 99th percentile of saves | 20 ms | 28 ms | 209 ms | 457 ms |
| 95th percentile of sound and video saves | 1 ms | 14 ms | 3 ms | 142 ms |
| Longest save of a screen | 0.23 s | 0.20 s | 0.87 s | 1.18 s |
| Longest save of sound or video | 2 ms | 22 ms | 0.26 s | 0.42 s |
| Average search | 3 ms | 3 ms | 52 ms | 49 ms |

At normal pace, one 14-minute run each on four Macs, no screen capture started more than a second late. The slowest saves took longer there too: the 99th percentile on the two busy Macs went from 331 to 431 ms and from 360 to 561 ms. CPU was the same on three of the four Macs, within 4%. On the fourth it was 8.1 s before and 9.7 s after. Single runs vary that much: a run with even more flushing took 8.3 s.

**On the busy Mac, about 1 save in 20 now took 0.2 seconds or more in these runs.** Before, it was about 1 in 100. Most of them are probably the saves that also do a merge, or the first save after one. At normal pace the 95th percentile on the two busy Macs went from 198 to 240 ms and from 113 to 237 ms. A typical save takes about the same time, up to 6 ms more at normal pace.

**Deletes take longer.** Each delete rewrites the whole search index, so the time grows with the history. These are made-up histories, with deletes working in small steps, while the app and a second program each saved again 0.05 seconds after their last save, about 2 to 17 times a second. The first number is the middle run, the second the longest.

| Delete | Runs each | Before | After |
|---|---|---|---|
| 1 of 12,000 moments (71 MB), quiet cloud Mac | 5 | 0.6 s, 1.5 s | 1.2 s, 1.5 s |
| 1 of 12,000 moments, busy cloud Mac | 5 | 0.9 s, 1.3 s | 2.9 s, 5.8 s |
| 1 of 12,000 moments, a Mac that is not in the cloud, also busy with builds | 3 | 2.7 s, 2.7 s | 3.2 s, 3.7 s |
| 120 of 12,000 moments, the same Mac | 3 | 4.7 s, 5.7 s | 4.8 s, 5.8 s |
| 1 of 44,000 moments (255 MB), the same Mac | 3 | 6.9 s, 7.3 s | 10.2 s, 10.7 s |
| 120 of 44,000 moments, the same Mac | 3 | 10.0 s, 10.4 s | 11.9 s, 14.3 s |

Every delete finished cleaning up, and none of the 1,239 saves made with the setting on failed. Larger histories and larger deletes were not measured.

**Saves can wait during a delete, with and without this setting.** Deleting 120 moments removes them in one step, and saves wait for it. With 44,000 moments the longest wait was 2.4 seconds before and 1.8 after. With 12,000 it was 2.8 before and 3.8 after. With three runs each, this doesn't show that the setting makes these waits longer or shorter. While one moment was deleted, no save waited more than 0.4 seconds on that Mac. On the busy cloud Mac, 31 of 254 saves then waited more than 0.2 seconds, against 1 of 115 before, and the longest 0.7 seconds, against 0.3.

## What happens while a save waits

- Sound waits in memory while a save runs. Videos are saved on their own queue, so the recorder keeps taking pictures.
- Screen text is not read while its own save waits. The text of a window that was open only in that time is missed.
- Searches and an open timeline in the app wait too, and the window can freeze for that time.
- During an ordinary merge, another program can go on saving. The first save after a merge also waits for the drive, and other programs wait for that save. After a delete or a cleanup, the merge also empties the journal, and other programs wait for it.
- A merge that fails, for example on a full drive, does not undo the save before it. SQLite keeps the journal and merges it later.
- A drive that does not support a full flush gets the ordinary one, as before.

The storage tests use a pretend drive that is slow, stuck or full at those moments. An older test holds a save up while the screen recorder runs. The sound recorder was not run against a slow drive.

## Limits

- **No real power cut or system crash was tested.** The test is harsher than most real ones, because on a real Mac other apps also make the drive store its data. How often damage happens on a real Mac is not known.
- 0 of 126 still allows a damage rate of up to about 1 in 40 in this test.
- A real external or network drive was not measured. The longest wait we saw was 1.2 seconds while recording, and 3.8 seconds during a delete on a Mac busy with builds. These limits are older than this change, but a drive that needs many seconds for each flush now reaches them sooner:
  - Another program's save waits up to 5 seconds. Sound and video are then tried again, about 30 seconds in all. After that most are kept for later, but automatic meeting sound, video of Recall's own windows and video kept only on this Mac are dropped.
  - Screen text is not tried again. The next reading of the screen saves it, unless the window has changed.
  - Quitting waits 10 seconds for each recorder. A recording still being saved then can be lost.
  - Pausing drops sound that is still waiting to be saved.
  - A delete can report more often that it has not finished cleaning up. Recall tries again by itself while the app is running.
- A drive that says it has stored data when it has not can still lose or damage it.

## Where to look

- `Sources/RecallStorage/Database.swift`
- `Tests/RecallStorageTests/JournalMergeTests.swift`
- `Tests/RecallStorageTests/SlowDriveTests.swift`
