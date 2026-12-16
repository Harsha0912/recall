# Hide save times while Delete Recent runs

The menu can update after a deletion commits but before Recall finishes checking the last screen save. In that gap it can briefly report a time for a deleted record. Hide the existing save times after confirmation and restore them when all outstanding requests have finished. Cancellation before confirmation leaves the menu unchanged.

A count lets two overlapping requests finish in either order. The tradeoff is that a retained save also loses its time label briefly. The operation stores no new timestamps and adds no periodic work.

See `AppDelegate+Actions.swift`, `MenuState.swift` and `MenuModel.swift` in `Sources/RecallApp`. The test `saveAgesStayHiddenUntilTheLastDeletionFinishes` covers new saves and overlapping requests in `Tests/RecallAppTests/MenuModelTests.swift`.
