# Keep timed hides in step with the clock

A timed hide is saved as a start and an end in `aiHiddenIntervals`. When the Mac's clock changes to a time before the start of a running hide, Recall adds a second stretch that starts at the new time and lasts for the time that was left, but never past the first end. This only ever adds time. A clock change never shortens a stretch that is already saved. The menu and Settings show the end of the stretch that applies now.

## Where it runs

The app does small jobs every 5 seconds. `AppHideClock` in `Sources/RecallKit/AppHideClock.swift` compares the wall clock with the continuous clock there and calls `ShareFilter.extendAppHides`. The new stretch reaches back to the last check. If the settings file can't be read or saved, the next check tries again. If there never was a file, there are no hides. A change that lands inside the saved stretch adds nothing.

Choosing a new time for a running hide keeps the earlier start and also saves a start of its own, 3 seconds before the change ([why](2026-12-23-a-timed-hide-starts-three-seconds-early.md)), both with the new end. `ShareFilter.setAppHide` does this for every change, even if the clock never moved, because the clock can still move back later. Joining the two would lose the later start, so removing the hide after such a move could cut more time than it did before this change. The menu and Settings still show one hide per app, with the end that was just chosen. Removing it ends every stretch that applies at that moment.

Only the settings file changes, in the format it already has. Saved records and the database stay as they are.

Tests: `Tests/RecallKitTests/AppHideClockTests.swift`.

## What this costs

- Some earlier records can be hidden too, because their times fall inside the new stretch.
- The first stretch applies again when the clock reaches it, even if the hide was removed before then.
- If a hide is changed, the clock moves back past that change and the hide is then removed, the stretch that began 3 seconds before the change applies again when the clock reaches it.
- The settings file grows by about 100 bytes for each stretch. A clock change can add a few, and each change to a running hide adds one.
