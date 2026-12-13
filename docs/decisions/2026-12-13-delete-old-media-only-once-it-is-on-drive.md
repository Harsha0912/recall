# Move old video and audio to Google Drive only once the copy is checked

When Google Drive is on, a retention run first asks what it would delete (a dry run with the same time) and uploads those files. A file leaves the Mac only when Drive reports the same size and MD5; a copy that was already on Drive is checked the same way. Any file that fails (no network, Drive full, a bad copy) stays on the Mac and the next run tries again.

The recording itself is not deleted: its database rows stay, so it is still found by search with no network, and it can be brought back from Drive (checked again) when it is opened. Retention then runs with `keepsMedia`, so neither the age limit nor the storage budget deletes a recording while Drive is on; the budget plans only with files still on the Mac. Old text is still deleted by `textRetentionDays` if that is set.

The person turned Drive on to keep their old recordings, so losing one because Wi-Fi was down would break that promise. The cost is that the Mac can go over its storage budget while Drive is failing; the menu will show the Drive problem so the person can fix it or turn Drive off.

This holds when Google drops the sign-in too (a sign-in in Google's Testing mode lasts seven days). The setting is stored apart from the sign-in, so a lost sign-in does not turn Drive off: runs keep every recording and the menu offers "Sign in to Google Drive again…". Deleting without a copy needs the person to turn Drive off, and the dialog says so. The switch is a file in the data folder, so `recall retention run` in the CLI sees it too; the CLI cannot upload, so while Drive is on it refuses to delete and leaves the cleanup to the app.

Tests: `oldMediaLeavesThisMacOnlyOnceItIsOnDriveAndStaysListed`, `oldMediaStaysWhenDriveCannotTakeIt` and `aCopyOnDriveThatDoesNotMatchIsNotTrusted` in `Tests/RecallKitTests/MediaArchiverTests.swift`, and `aRunThatKeepsMediaDeletesNoRecordings` in `Tests/RecallKitTests/StorageBudgetTests.swift`.
