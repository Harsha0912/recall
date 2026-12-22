# Rank half-remembered searches

People search with one word, a typo, a wrong word or a rough idea. On a generated busy week (`bench/search-week.md`), the right moment was usually in the history but not near the top.

- **Speech lost every tie.** Meaning matches from screens and from speech were two lists. The best screen and the best remark got the same score, and the screen came first. When no moment had every word, speech could never be first, however close it was.
- **One wrong word threw away the right ones.** Keyword search needs every word, so after a typo only meaning search was left, and it did not know that the other words matched.
- **Agreement beat evidence.** A row with some of the words, low in both lists, could rank above a row with every word.
- **Repeats took the page.** Views of one page with the same matching lines filled several of the first places. Only copies with the same full text were grouped.

## What changes

1. Rows with every word come before rows without. Meaning still orders rows inside each group.
2. When no row has every word, a hybrid search gives each meaning match a bonus for the share of the query's words it holds close together: 0.3 times the share cubed, added to its similarity. Two words of three add 0.09. One word of five adds almost nothing. On a screen the words must be on the same or the next line, or in the title, app or address. Filler words do not count and simple word endings are ignored.
3. In that case, and in meaning mode, screens and speech take turns. Speech goes first only when its best match is more than 0.03 closer than the best screen, because a short remark scores a little higher than a long page that fits as well. Meaning mode gets no word bonus.
4. A screen whose matching lines, app and title repeat a higher result moves below the other results. It is not hidden or counted as similar, and a changed line keeps its place.
5. A small search reads more rows per source: twice the limit plus 40, or three times the limit when that is more. The number always grows with the limit, because later pages of Quick Search depend on it.
6. Rank fusion uses k = 10 instead of 60, so a high place in one list counts for more than a low place in two.

This revises "Hybrid search fuses ranks with reciprocal rank fusion" and "RRF uses k = 60" in `DECISIONS.md`, and adds to `2026-12-21-keep-distinct-search-results-visible.md`.

## What was tried and dropped

A first version ran a second keyword search for any of the words. It helped typos a little more, but a long page sharing one ordinary word with a question could pass the best meaning match. Questions asked in other words lost their answer. The bonus only reorders rows that meaning search already found, so no new query runs, and the match labels and the weak match note keep their meaning.

Counting words anywhere on a page was dropped too. An inbox can hold every word of a question on unrelated lines, and it passed the right screen.

One list ordered by similarity alone was also dropped. One source could fill the whole page. Letting the closest match go first without a margin put remarks above the right screen too often.

## What stays

Keyword mode still needs every word, and so does a search without a meaning model. Phrase search, filters, dates and hidden apps work as before. The database, its queries, the index and the model do not change.

## Costs

- When speech is clearly closer, a screen that used to be first in a question asked in other words is now second. On generated weeks about as many remarks gain first place as screens lose it.
- A return visit to an unchanged page can move below a different page.
- A meaning-only row no longer rises above rows that have every word.
- A search for two things that were never seen together still returns the nearest moments, often without a note. The similarity of such a match is as high as that of a right answer, so no floor separates them.
- One common word still has dozens of equal answers. Ranking cannot tell which one was meant.
- Filler words and word endings are English only.

The tests are in `SearchRankingTests.swift`. `WeakMatchTests.swift` used to expect an unrelated screen above speech with the exact words. It now expects the speech first.
