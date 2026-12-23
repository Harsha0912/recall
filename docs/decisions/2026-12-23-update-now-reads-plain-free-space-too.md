# Update Now reads plain free space too

On drives other than the startup drive, macOS can answer 0 when asked how much space is free for important use. Update Now took that as a full disk and told people to free up space, each time.

Tried on macOS 27.2: `/System/Volumes/Preboot` answers 0 for important use and has over 100 GB of plain free space.

- Update Now uses `DatabaseUpgrade.availableBytes(in:)`, as the safety copy before an upgrade does. When the answer is 0 or missing, it takes the plain free space.
- A drive that is really full is still refused, and one that gives no answer at all still counts as unknown.

See `aDriveWithoutAnAnswerForImportantUseIsNotTakenAsFull` in AppUpdaterTests.
