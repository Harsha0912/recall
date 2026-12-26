# Delete Recent runs on its own thread

Swift gives the whole app about as many shared threads as the Mac has cores. Work that waits for the history without giving its thread back keeps one of them.

While a large delete held the history, these could each keep a shared thread: the delete, the screen text reader, both sound recorders, the workers that turn sound into words, the meaning index and the cleanup of the search index. The Today summary asked again every minute without checking whether its last question was answered, and could keep one more each time. When none were left, the screen recorder stood still and dropped pictures.

In a test with six shared threads and the history held for four minutes, the largest gap in the pictures was 204 seconds. With only the Today change it stayed the same. With the delete on its own thread as well it was 2.7 seconds. The hold was a made-up wait, not a real delete.

So **Delete Recent** in the menu now runs on its own thread, and Today asks again only once its last question is answered. What is deleted, and in which order, doesn't change.

Everything else in that list still waits on shared threads. So do automatic cleanups, and searches or timelines someone opens during the delete. If enough of that comes together, pictures can still stop until the delete lets go. Moving more of it would leave more room, but changes more of the recording.

This doesn't make the delete shorter. While it holds the history, the text of new pages is not saved.

Files: `RecentDeleter.swift`, `OwnThread.swift`, `AppDelegate+Actions.swift`, `AppDelegate+Session.swift`. Tests: `DeleteOnOwnThreadTests.swift`. No test covers the two places in `AppDelegate`.
