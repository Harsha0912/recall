# A timed hide lasts until the latest saved time

This follows `2026-12-21-keep-timed-hides-in-step-with-the-clock.md`. If the Mac's clock moves back while a timed hide is on, Recall has already saved records with later times than now.

The rule: a timed hide that is ended early lasts at least until the latest time Recall has already recorded, and never past the end it had. With a steady clock that time is not later than now, so the hide ends at once, as before.

## Where the latest time comes from

- `AppHideClock` remembers the times this session covered before each clock change, down to a hundredth of a second backwards. That includes video that is still being recorded.
- The database gives the latest text record, picture or pin before the hide's end. This covers earlier sessions.

Records of every app count, not only the hidden one, because its window can be visible beside another app. The lookup uses the existing time indexes and runs off the main thread, before the settings file is locked. The clock is checked again after the lookup. If it moves back between that check and the save, the change is refused and can be tried again.

A new hide, more time and Always are saved at once, without a lookup. Always leaves a running timed hide underneath as it is.

If the hide stays on, the message after the change says until when. The menu and Settings show the end of the stretch that applies now. After a large clock change another stretch can follow it, and the message counts that too.

## What this costs

- After the clock moves back, Remove can take until that time to have an effect. New records of the app are hidden until then. This is also true for a hide that was started after the clock moved, because Recall can't tell which later records it covered.
- Ending a timed hide early needs the history to be open and readable. If it isn't, nothing changes and Recall says so.
- Removing Always after a timed hide underneath it has ended leaves that timed hide's whole stretch private.
- If Recall quits before a finished video could be added to the database, its pictures aren't counted until they are recovered at a later start. Ending the hide before then can leave them out.

The settings file keeps its format, and no saved record changes.

Code: `ConfigFile.setAppHide`, `AppHideClock.latestRecord` and `RecallDatabase.latestScreenTime`. Tests: `Tests/RecallKitTests/AppHideSavedRecordsTests.swift`.
