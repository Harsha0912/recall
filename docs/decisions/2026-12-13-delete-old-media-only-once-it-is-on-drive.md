# Delete old video and audio only once it is on Google Drive

When Google Drive is on, a retention run first asks what it would delete (a dry run with the same time), uploads those files, and deletes only if every upload worked. If any upload fails (no network, Drive full, a bad copy), the run deletes nothing and the next run tries again.

The real run gets the list of uploaded files (`onlyMedia`), so a storage-budget pass that measures the disk again cannot delete a file that never reached Drive; when it holds a file back, it also skips deleting old text that run.

The person turned Drive on to keep their old recordings, so losing one because Wi-Fi was down would break that promise. The cost is that the Mac can go over its storage budget while Drive is failing; the menu will show the Drive problem so the person can fix it or turn Drive off.

One exception keeps the disk from filling forever: when Google says the sign-in is no longer valid, `DriveSession` forgets it, Drive counts as off, and later runs delete as they did before Drive. A sign-in in Google's Testing mode lasts seven days, so this case is real until the consent screen is published.

Tests: `oldMediaIsDeletedOnlyAfterItIsOnDrive` and `oldMediaStaysWhenDriveCannotTakeIt` in `Tests/RecallKitTests/MediaArchiverTests.swift`, and `aRealRunDeletesOnlyTheMediaItIsAllowedTo` in `Tests/RecallKitTests/StorageBudgetTests.swift`.
