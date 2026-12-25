# Keep history when the disk is low

When `storage.budgetGB` is not set, the storage budget was a quarter of the free disk plus what Recall uses, up to the tier budget. Another app could fill the disk for an hour, and if the cleanup ran in that hour, Recall deleted most of its video. The space came back later. The video didn't.

With generated history on `main`, 36 GB of video and 1 GB free, one cleanup left 9 GB: the last 3 of 12 days.

## What we chose

- **Recall keeps its history and stops growing.** When space is low, one cleanup deletes at most as much as was recorded since the last one, oldest first. "Low" means what it always did: Recall uses more than a quarter of the free disk plus its own size.
- **What was added** is the smaller of two numbers: how much Recall's size grew since the last cleanup, and the size of the video and audio recorded since then. The first leaves room for what expired. The second means that a wrong size can't cost old history. A clock change or an import would have to fool both.
- **One measurement** decides the limit, what to delete and what is left over. With two, anything written in between would cost an old recording.
- **Recordings are deleted whole, so only those that fit go.** What's left over counts toward the next normal cleanup. Local-only recordings that ended at the same time go together or stay.
- **The last cleanup's time and size stay in memory.** After a start, the first cleanup deletes no recordings or text for lack of space. Nothing new is stored. They move after every cleanup that got as far as a plan, even with errors, because what it planned and didn't delete is left over. Otherwise the same recordings would be counted twice.
- **What a full backup keeps on this Mac doesn't make space low.** Its temporary folder and its safety copy are added back to the free disk and don't count as Recall's own size.
- **Copies of the database from before an upgrade still go first** when space is low. They repeat what the database holds.
- **Settings > Storage says when the limit deleted something,** what kind, how new and how to keep more. Freeing space is suggested only when low space caused it. The advice follows the latest cleanup. The line stays until Recall quits.

## What stays the same

A budget set by hand, the tier budget of 20 or 50 GB, the keep-until dates, the last 24 hours, audio waiting for its text, and when cleanup runs.

## What it costs

- Recall no longer gives space back when other apps need it. The person frees space, deletes history or sets a budget. Video recording still stops below 5 GB free.
- **Recall can still grow on a low disk** by text, by up to the size of the oldest recording that doesn't fit yet, and by what it records between a cleanup and the next start. With Google Drive off, if it never stays open for 6 hours, only the keep-until dates, the 20 or 50 GB budget and the stop on video below 5 GB free hold it back.
- What expires isn't given back. After a quiet week on a low disk, Recall stays at the smaller size until it restarts or there is room.
- With `storage.deleteOldTextWhenFull` on, deleting old text can also delete recordings of Recall's own window, as before. Those don't count toward what was added.
- **With Google Drive on, Recall can grow more on a low disk.** A cleanup moves only as much old media to Drive as was recorded since the last one, and carries nothing over. Otherwise weeks of it could go at once when Drive is turned off or signed in again. So what doesn't fit is forgotten each time, less than one recording, and recordings that can't be uploaded use up the amount.
- **While Drive is signed out, no video or sound leaves this Mac,** as before, apart from local-only video. Only the stop on video below 5 GB free holds Recall back then. The first cleanup after signing in again can take up to about twice what was recorded since the last one. Only local-only video, or old text if that may be deleted, can go for good that way.
- What was recorded looks back 10 extra minutes, to catch a recording that was still open. So one cleanup can delete up to about that much more than was recorded.

This replaces the part of `2026-12-12-fit-the-storage-budget-to-free-disk.md` that says Recall deletes more when other apps fill the disk.

## Where to look

- `Sources/RecallCore/RetentionPolicy.swift` (`limit`)
- `Sources/RecallKit/RetentionJob.swift` (`storageBudget`)
- `Sources/RecallKit/StorageBudget.swift` (`LowSpaceLimit`, `plan`)
- `Sources/RecallKit/RetentionSchedule.swift` (`finished`)
- `Tests/RecallKitTests/StorageLimitKeepsHistoryTests.swift`
