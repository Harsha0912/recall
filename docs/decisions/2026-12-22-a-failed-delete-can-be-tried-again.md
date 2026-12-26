# A failed delete can be tried again for the same time

If a delete fails, a second try should cover the same time as the first, not count back from a later moment.

## What we chose

**The period is fixed when the person clicks Delete.** If the delete fails, the alert offers Try Again, which reuses it, also after another failure. Choosing Delete Recent in the menu still counts from now.

**The first try has no end, as before.** It also removes what was dated ahead by a wrong clock. A retry ends at the click, so newer recordings stay. It leaves what is dated ahead, and the alert and the result say so. A fresh Delete Recent removes that.

**A retry does not empty Recall's memory again.** The first try did, and doing it again would lose newer sound and video.

**Recordings of Recall's own windows go up to now,** as with every delete, with everything else in those videos. They may show what is being deleted. The alert says so before Try Again is clicked.

**After the clock was set back by more than half a second there is no retry.** New recordings could carry times inside the period.

**Nothing is saved.** Closing the alert or quitting forgets the period. The alert names the exact times, so a longer period can be chosen instead. If nothing in the menu reaches back that far any more, it gives a command for Terminal, counted from the moment the message opens, and says until when it reaches back far enough. The Mac may have been locked, so someone can read it much later. The command names the app's full path, because a downloaded copy doesn't add `recall` to Terminal, and the history folder, because Terminal may be set to another one. If the clock was set back since the click, there is no command, because it would count back from the wrong time.

Two things follow from having an end:

- A page that was seen again only after the end does not count as open during the period.
- A file still waiting for its record is matched by the recording times in its note when it was written after the end. If the note cannot be read, the file stays and the result says so. If the key cannot be read, the retry fails and can be tried again.

## Limits

- A recording that began just before the click and ran on is deleted whole, as in every delete.
- A clock set back and then forward again before the retry is not noticed.
- `recall delete` still counts from each run. After a failure it says so.

## Where to look

- `Sources/RecallKit/DeletionPeriod.swift`
- `Sources/RecallKit/RecentDeleter.swift`
- `Tests/RecallKitTests/DeleteRetryTests.swift`
