# Read vectors straight through when a search has a time limit

The straight scan was only used for a search with no filter at all. AI apps often add `since` or `until`, for example for "last week". Then every search went back to the slow way: look up each moment, check its time and the hide rules, then read its vector.

- **Now** a search with only a time limit first lists the moments in that time from the time index, which is small and already there. The scan scores every vector as before, but only listed moments can take a place. Speech works the same way, by when it started.
- **With hide rules on,** the list is checked against them while it's made, and leaves out hidden moments and Recall's own windows. The best moments are checked once more after the scan, and again when their text is read.
- **Same results.** The limits mean the same as in the slow way: from `since`, up to but not including `until`. Moments outside the time never push out one inside it.
- **Short times stay as they were.** With both ends set and few vectors in between, the search already read only those.
- **An app or a speaker** as a filter still goes the slow way.
- **The list is read in pages,** so recording never waits long for the database. Many moments with exactly the same time make the page grow until it gets past them.
- **Changes during a search.** The delete counter is read before the list and again at the end, so a delete in between starts the search again.
- **Search time.** With a time limit, hidden moments are left out before the scan, so how many of them match a question doesn't change how long the search takes.
- **Memory:** the list holds one number for each moment in that time, for as long as the search runs.
