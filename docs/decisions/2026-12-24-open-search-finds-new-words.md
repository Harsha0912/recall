# An open search shows words that are saved a moment later

Someone searches for what was just said, before Recall has saved it. The window said "No close match" and stayed that way, even after the words were saved, until the search was typed again.

**The rule.** While a search with words shows nothing or only the nearest matches, the window checks about once a second whether something was saved since that search began: a new spoken line, a new page, or a page that was seen again. If so, it searches again, by words alone and without the model. These searches start at least 3 seconds apart. The list changes only if a result has the words. It then holds only results found by words.

**Return on "No close match"** checks once more first, without waiting for the 3 seconds, and searches if something was saved. A new match is shown and not opened, because the list has just changed. Otherwise the nearest one opens. A second Return opens it at once. If that takes a moment, the search icon turns into the usual progress sign. Closing the window ends it. For a list that isn't watched or was used, Return opens the row at once, as before.

**What was saved before.** The mark is read before the search, so a line saved during the search still counts as new. For pages it holds each page last seen in the 5 minutes before the search, with the time, under the search's app filter. Pages the search leaves out, such as emptied ones and Recall's own windows, aren't in it. The last search for the typed words waits for this small lookup.

**Nothing moves under someone's hand.** This search leaves a list with rows alone for good once it was used: a row picked, marked or opened, the list clicked or scrolled, or a result, the timeline or Settings opened over it, also when that is over again or happens during the look. A row picked in the list before, while typing on, counts too. An empty list has nothing to protect and keeps looking.

**Hidden and deleted things.** The new search is the normal one, with the same filters and the same last check that every result is still there. Then access is checked once more before the list changes. Quick Search has no hide rules of its own: apps hidden from AI show here as before. A result deleted right after the last check can stand in the list until the next check, about 2 seconds later, as in a typed search.

**What it costs.** Worked out from the code and from earlier runs on a generated history of 90 days, which aren't published here. This change itself wasn't timed.
- **The check** reads the newest spoken line and the pages first seen in the last 12 hours, over the index by time. In those runs, Replay read all pages of the 90 days in 28 ms. So even a day with ten times as many pages should stay under 5 ms, or 0.5% of a core.
- **The search by words** can run twice each time, because a short list is checked against a deeper one. A whole search for a rare word took 21 ms in one run, meaning included, so about 1.5% of a core at one every 3 seconds. The words part of a search for a common word took 136 ms. Words that are common but never stand together could therefore take 9%.
- **So it slows down.** After 3 minutes without typing, an arrow key, Return, a new filter or opening the window, it checks every 30 seconds. That keeps this worst case under 1%. The next such use brings back the normal pace, unless it ends the looking. A longer history costs more, at both paces.
- While nothing is saved or deleted, there is no search, except one more after a check or search that failed.

**What it doesn't do**
- Searches by **Meaning** and those for a time that is over, such as Yesterday, don't look again. A new match found only by meaning doesn't appear by itself.
- A spoken line that gets its speaker's name later isn't noticed under a speaker filter. Neither is a page saved more than 5 minutes after it was seen, or one first opened over 12 hours ago. All are found when something else is saved that the filters let through. With the app filter on Recall itself, new pictures of its windows are never noticed: search again to see them.
- A page seen again without new text leads to a search too, and so can deleting the newest spoken line.
- VoiceOver isn't told about a new match unless Return was waiting for one.

Tests: `SearchNewWordsTests.swift`, `LastSeenTests.swift`.
