# An open message holds nothing up

December 23, 2026

After a delete, Recall opened "Deletion result" from inside a task. macOS runs one such task at a time on the main queue, so everything else waiting there stood still until someone chose OK: sending a delete to Google Drive, the log, `app-status.json` and the check once a second for a call. A call that Recall had confirmed lost its sound after 2.5 seconds.

Recall now asks the main run loop to open these messages, and the task waits without holding the queue. This covers all five messages after a delete, and the one that says Recall could not change the local server. The messages about hidden apps and never recorded apps already opened this way.

- **What the messages say, their buttons and when they come forward** stay the same.
- **Messages opened from a menu or a button** never held the queue, so they open as before. Updates and call offers now wait for them too.
- **An update waits** while any of these messages is open, and so does one that someone asked for with Update Now. Updates from a local build relied on the held queue for that, so they now check for a message themselves. Going back from a local build that didn't work doesn't wait: Recall quits, unless a "Try Again" question is open. That one [has to be answered first](2026-12-23-a-quit-waits-for-a-confirmed-delete.md).
- **`recall quit` no longer waits** for a message that only informs. On a test Mac with macOS 26.2, an app could quit itself while a message like these was open.
- **A meeting offer can now appear behind an open message.** While the message is open, macOS doesn't pass clicks to other windows of Recall, so close the message first. The 25 seconds to answer the offer count from then, give or take a second.

`OpenMessageTests` puts work on the main queue while the messages after a delete are open, except the one about a clock that was set back. `MissedOfferTests` keeps one open during an offer.
