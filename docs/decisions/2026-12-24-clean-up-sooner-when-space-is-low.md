# Clean up sooner when space is low

Cleanup runs at launch and every 6 hours. On a disk that is filling up, recordings that are past their date could stay for up to 6 hours, until there was hardly any room left to delete them from the database.

## What we chose

- When less than 5 GB is free, Recall starts an early cleanup, unless the app started any cleanup in the last hour. A `recall retention run` doesn't count. 5 GB is also where video recording stops.
- **It is the normal cleanup with three things left out:** the storage limit, old text, and database copies from before an upgrade.
- **No storage limit,** because the limit deletes recordings that aren't past their date. Another app can fill the disk for a few minutes, so that decision stays with the normal cleanup. An early one also leaves that cleanup's times and sizes alone.
- **No text,** because it takes little space, and removing it rewrites both search indexes, which holds up saving and needs room of its own.
- **No database copies,** because with little room a later step can fail, and then the copy should be there.
- **The date guard applies as always.** If the Mac's date jumped, an early cleanup deletes nothing. While Recall waits for the date, none starts.
- If the disk is completely full, an early cleanup [makes room](2026-12-24-make-room-for-cleanup-on-a-full-disk.md) like a normal one.
- Recordings of Recall's own windows keep their shorter time, here too.

## What people see

`recall status` keeps showing the last normal cleanup, because that one covers everything. If something failed in the latest early one, it says so after that line. If the last normal cleanup failed, it shows both, because old text and the storage limit still wait. If the normal one was held back by the older Google Drive setting, that is over once an early one ran, so only the early one is shown.

## What it costs

On a Mac that stays below 5 GB free, there are up to five more cleanups between two normal ones. Each looks through the media folder and the database, also when it finds nothing to delete. Saving waits during its database step. How long that takes with a long history isn't measured.

Limits changed in `config.json` count once Recall is reopened, as before. Until then an early cleanup still uses the old ones, so a raised limit can come too late within an hour instead of 6.

**Recall's window can close once an hour.** On such a Mac, something usually expires every hour, and [the window closes after each cleanup that removed something](2026-12-22-close-the-window-after-a-cleanup.md). The words of the search are kept.

## Where to look

- `Sources/RecallKit/CleanupTimer.swift`
- `Sources/RecallKit/RetentionJob+Early.swift`
- `Sources/RecallApp/AppDelegate+Actions.swift` (`runRetentionIfDue`)
- `Tests/RecallKitTests/EarlyCleanupTests.swift`
