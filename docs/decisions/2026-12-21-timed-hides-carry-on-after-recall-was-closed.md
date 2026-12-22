# Timed hides carry on after Recall was closed

This follows `2026-12-21-keep-timed-hides-in-step-with-the-clock.md`, which compares the wall clock with the continuous clock while the app runs. A clock change while Recall is closed needs a time from before it closed.

`app-status.json` already has one, `writtenAt`. `AppHideClock.resuming` starts from that time if it is later than now, and the first check then carries on any hide that was running.

The app always checks the clock just before it replaces the status, at launch, while it runs and when it quits. So a clock change is normally noticed before its new time is written. The status is also written each time a hide is changed, and as soon as a status update finds the clock earlier than the last status.

## What this costs

- The time Recall was closed is not known, so a hide can last longer than chosen. An old status can bring back a hide that ended after it was written.
- Without a readable status file, the hide stays as it was saved. If the settings file can't be read or saved, Recall tries again while it is open, but not after it is closed.

This only adds time to a hide. Nothing new is stored, and no format changes.

Tests: `Tests/RecallKitTests/AppHideLaunchTests.swift` and `Tests/RecallAppTests/StartupStatusTests.swift`.
