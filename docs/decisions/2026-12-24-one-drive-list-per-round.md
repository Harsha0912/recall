# One Drive list per round of recordings

While Back Up Everything is on, Recall copies recordings to Google Drive every 15 minutes. Each round asked Drive for the list of all files, and the check that the last database backup is still whole then asked for the same list again. Now an ordinary round asks for it once.

`copyRecordings` reads the saved state, asks for the list, and looks in it for the files of the last backup. Its report also says whether one may be missing or have the wrong size. If not, the check is over. If so, `startOverIfIncomplete(after:)` runs `startOverIfIncomplete()`, which works as before: it asks Drive for a new list and decides from that one alone.

So one bad list from Google can't make Recall send the whole history again. The account, the sign-in and the saved state are checked again before anything starts over.

- If Drive holds a name twice, the newest copy counts in both lists.
- The check also runs when a round ends early because this history has no backup of its own yet, or Drive holds one it didn't make.
- A round that ends in an error skips the check, as before. A recording that was refused doesn't end the round.

What it costs: the first list is as old as the round, which sends up to 100 recordings. If a backup file goes missing during a round, Recall notices it at the end of the next round that finishes. When a file seems to be missing, there are still two lists.

Files: `FullBackup.swift`, `FullBackup+Recordings.swift`, `AppDelegate+FullBackup.swift`. Tests: `OneListPerRoundTests` in `FullBackupRecordingsTests.swift`. No test covers the call in `AppDelegate`.
