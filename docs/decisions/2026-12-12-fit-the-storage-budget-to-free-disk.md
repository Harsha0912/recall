# Fit the storage budget to the Mac's free disk space

**Changed on 2026-12-22:** the budget no longer shrinks below what Recall already uses, except by what was recorded since the last cleanup. See `2026-12-22-keep-history-when-the-disk-is-low.md`.

The storage budget was a fixed 20 GB (light tier) or 50 GB (heavy tier). On a Mac with little free space, that let Recall fill the disk before the budget did anything. Now, when `storage.budgetGB` is not set, the budget is the smaller of the tier budget and a quarter of the room Recall has: free disk space plus what Recall already uses. It is never under 1 GB. A budget the user sets is used as is.

Why free space plus Recall's own use: when Recall deletes its own old video, free space goes up by the same amount, so the room stays the same and the budget does not move each run. APFS snapshots, such as Time Machine's local ones, can hold deleted blocks for a while; then the budget drops by a quarter of what was deleted and settles, it does not run away. When other apps fill the disk, the room shrinks and Recall deletes more of its oldest video and audio, in the same order as before.

Why a quarter: it leaves most of a small disk to the user, and on a large disk the tier budget is still the limit. Example: 15 GB free and Recall at 3 GB gives a 4.5 GB budget instead of 20 GB.

Apple's "Optimize Mac Storage" also keys off free space, and users say they cannot tell what it will evict ([Eclectic Light](https://eclecticlight.co/2024/03/11/icloud-drive-in-sonoma-optimise-mac-storage-or-not/)), so `recall status` prints the budget in use and `recall config` says it can shrink.

If free space cannot be read, the tier budget is used, as before. The budget is checked when the retention job runs, at launch and every 6 hours, so a disk that fills faster than that is not caught in between.

Code: `RetentionPolicy.budget(used:free:)`, `RetentionJob.storageBudget()`. Tests: `withoutABudgetSettingTheBudgetShrinksToAQuarterOfTheRoomRecallHas`, `theRetentionRunFitsTheBudgetToFreeDiskSpace`.
