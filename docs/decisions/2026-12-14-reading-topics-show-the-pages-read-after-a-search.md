# Show the pages read after a search under each reading topic

`get_current_context` lists the top topics the user searched for in the last 3 days. Each topic now also lists up to 3 pages the user opened soon after one of its searches, and topics with more reading rank higher.

## What counts as a page read after a search

`RecallQueries.readingPages` turns the last 3 days of moments into pages. A page is one title and host from a moment with a URL. Search results pages are left out, because their titles repeat the query. Each page keeps every time it was opened, which is each time it comes back on screen after another window, and its total time on screen from `DwellEstimator`, the same estimate the day recap uses.

`ReadingRanker.rank(_:pages:now:limit:)` attaches a page to a topic when both of these hold:

- The page was opened between 0 and 5 minutes after one of the topic's searches.
- Its title shares at least one stemmed word with the topic's searches, using the stemmer the ranker already uses for clustering. Only the title counts, not the host, so a page is not attached just because it is on a search site.

When more than 3 pages match, the ranker keeps the 3 with the most time on screen.

## How reading changes the order

A topic's dwell is the total time on screen of its attached pages, at most 3 of them. The topic's score is multiplied by `1 + 0.5 * ln(1 + dwell in minutes)`. A topic with no attached pages keeps its old score. Ten minutes of reading multiplies the score by about 2.2, so a topic the user read about can rank above a topic they only searched for once.

The ranker stays pure. The server reads the moments and passes the pages in, so the tests in `Tests/RecallKitTests/ReadingRankerTests.swift` need no database.

## How the note shows them

Each topic line can be followed by one line, for example `  read after: Actors | Swift docs`. Each page shows its title, or its host when the title is empty, cut to 40 bytes with the same `shortLabel` clean-up the topic labels use.

The note must stay under 1,300 bytes. Pages are the first thing to go: the note drops page lines from the lowest topic up until it fits with every recent line, and only then trims recent lines as before. Topic lines are never dropped. The cost is that after a busy half hour the pages often do not show at all. We chose that because the recent lines say what the user is doing now, and the pages only add detail to a topic that is already listed.

## Cost

Building the note now reads 3 days of moments without their screen text, so `DwellEstimator` can work out the time on screen. On a heavy user this can be many thousands of rows, and nobody has timed it yet. If it is slow, the next step is a grouped SQL query for pages with URLs only.

Read `Sources/RecallKit/ReadingRanker.swift`, `Sources/RecallServer/RecallQueries+Current.swift` and `Tests/RecallServerTests/CurrentContextTests.swift`.
