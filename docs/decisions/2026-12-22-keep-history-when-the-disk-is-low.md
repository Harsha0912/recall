# Keep history when the disk is low

When `storage.budgetGB` is not set, the storage budget was a quarter of the free disk plus what Recall uses, up to the tier budget. Another app could fill the disk for an hour, and if the cleanup ran in that hour, Recall deleted most of its video. The space came back later. The video didn't.

With generated history on `main`, 36 GB of video and 1 GB free, one cleanup left 9 GB: the last 3 of 12 days.

## What we chose

- **Recall keeps its history and stops growing.** When space is low, one cleanup deletes at most as much as was recorded since the last one, oldest first. "Low" means what it always did: Recall uses more than a quarter of the free disk plus its own size.
- **What was added** is the smaller of two numbers: how much Recall's size grew since the last cleanup, and the size of the video and audio recorded since then. The first leaves room for what expired. The second means that a wrong or partial size can't cost old history.
- **The last cleanup's time and size stay in memory.** After a start, the first cleanup deletes nothing for lack of space. Nothing new is stored. A cleanup that fails doesn't move the mark.
- **Copies of the database from before an upgrade still go first** when space is low. They repeat what the database holds.
- **Settings > Storage says when the limit deleted something,** what kind, how new and how to keep more. Freeing space is suggested only when low space caused it. The line stays until the limit deletes again or Recall quits.

## What stays the same

A budget set by hand, the tier budget of 20 or 50 GB, the keep-until dates, the last 24 hours, audio waiting for its text, and when cleanup runs.

## What it costs

- Recall no longer gives space back when other apps need it. The person frees space, deletes history or sets a budget. Video recording still stops below 5 GB free.
- Recall can grow a little on a low disk: by what it recorded between the last cleanup and a restart, by text, and by up to one recording when a cleanup overlaps it.
- One file can go beyond the limit, because recordings are deleted whole.
- With Google Drive on, a low disk now moves only as much old media to Drive as was recorded since the last cleanup.

This replaces the part of `2026-12-12-fit-the-storage-budget-to-free-disk.md` that says Recall deletes more when other apps fill the disk.

## Where to look

- `Sources/RecallCore/RetentionPolicy.swift` (`limit`)
- `Sources/RecallKit/RetentionJob.swift` (`added`)
- `Sources/RecallKit/RetentionSchedule.swift` (`finished`)
- `Tests/RecallKitTests/StorageLimitKeepsHistoryTests.swift`
