# Show one action when recording and disk warnings overlap

Keep the disk notice visible. If the menu already offers Retry, Permissions or Diagnostics, keep that action. Otherwise the disk notice opens Storage when Settings is available.

ReCall used to show two actions together. A person trying to restart recording could choose Storage and still need to fix a database or permission problem. The cost is an extra trip through Settings to open Storage while another warning takes priority. When the Mac is asleep or locked, the notice only reports the disk state because the app cannot open Settings. The same limit keeps the Deletion Incomplete warning visible but disabled until Settings is available.

See `Sources/RecallApp/MenuModel.swift`, `Sources/RecallApp/AppDelegate+Actions.swift` and `Sources/RecallKit/DiskSpace.swift`. The tests `diskAndCaptureProblemsShareOneRecoveryAction` and `diskWarningRespectsSettingsAvailability` in `Tests/RecallAppTests/MenuModelTests.swift` cover RECAL-69 and RECAL-85 together.
