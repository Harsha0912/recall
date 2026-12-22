# Rank half-remembered searches

People search with one word, a typo, a wrong word or a rough idea. On a generated busy week (`bench/search-week.md`), the right moment was usually in the history but not near the top.

- **Speech lost every tie.** Meaning matches from screens and from speech were two lists. The best screen and the best remark got the same score, and the screen came first. When no moment had every word, speech could never be first, however close it was.
- **One wrong word threw away the right ones.** Keyword search needs every word, so after a typo only meaning search was left, and it did not know that the other words matched.
- **Agreement beat evidence.** A row with some of the words, low in both lists, could rank above a row with every word.
- **Repeats took the page.** Views of one page with the same matching lines filled several of the first places. Only copies with the same full text were grouped.

## What changes

1. Rows with every word come before rows without. Meaning still orders rows inside each group.
2. When no row has every word, a hybrid search gives each meaning match a bonus for the share of the query's words it holds close together: 0.3 times the share cubed, added to its similarity. Two words of three add 0.09. When the query has two such words or more, one shared word alone adds nothing. On a screen the words must be on the same or the next line, or in the title, app or address. Filler words do not count and simple word endings are ignored.
3. In that case, and in meaning mode, screens and speech take turns. Speech goes first only when its best match is more than 0.03 closer than the best screen, because a short remark scores a little higher than a long page that fits as well. Meaning mode gets no word bonus.
4. A screen whose matching lines, app and title repeat a higher result moves below the other results. It is not hidden or counted as similar, and a changed line keeps its place.
5. A small search reads more rows per source: twice the limit plus 40, or three times the limit when that is more. The number always grows with the limit, because later pages of Quick Search depend on it.
6. Rank fusion uses k = 10 instead of 60, so a high place in one list counts for more than a low place in two.

This revises "Hybrid search fuses ranks with reciprocal rank fusion" and "RRF uses k = 60" in `DECISIONS.md`, and adds to `2026-12-21-keep-distinct-search-results-visible.md`.

## What was tried and dropped

A first version ran a second keyword search for any of the words. It helped typos a little more, but a long page sharing one ordinary word with a question could pass the best meaning match. Questions asked in other words lost their answer. The bonus only reorders rows that meaning search already found, so no new query runs, and the match labels and the weak match note keep their meaning.

A bonus for a single shared word was dropped as well. "home" in "when do I have to be home for the package" lifted a page of news called Home above the answer. Counting common words for less helped about as much and needed more code.

Counting words anywhere on a page was dropped too. An inbox can hold every word of a question on unrelated lines, and it passed the right screen.

One list ordered by similarity alone was also dropped. One source could fill the whole page. Letting the closest match go first without a margin put remarks above the right screen too often.

## What stays

Keyword mode still needs every word, and so does a search without a meaning model. Phrase search, filters, dates and hidden apps work as before. The database, its queries, the index and the model do not change.

## Time and memory

An early version read every line of every candidate several times, which made searches over long pages up to six times slower. Now one pass over each page finds the words, and preview text is built only for the results that are shown.

Both versions ran twice, taking turns, on one cloud Mac with 10 GB of memory and generated history. Middle times in milliseconds, before and after:

| Search | At most 10 results | At most 40 results |
|---|---|---|
| 1,600-character pages, long question with a typo | 4 → 6 | 11 → 10 |
| 8,000-character pages, long question with a typo | 22 → 25 | 42 → 38 |
| 8,000-character pages, every word found | 31 → 38 | 64 → 51 |
| 50,000-character pages, long question with a typo | 63 → 80 | 109 → 111 |
| Four weeks of history | 68 → 69 | 81 → 74 |

Quick Search asks for 40. Searches for 10 cost a little more because they read twice as many rows. Peak memory stayed at 59 MB.

## Costs

- Some questions in other words, or with only a rough idea, lose the right screen from first place to a remark, and a few lose it from the top five. In generated weeks used for tuning, counting only questions about a screen:

  | Model | Questions | First, before and after | In the top five, before and after |
  |---|---|---|---|
  | bge-small-en-v1.5 | 232 | 63 → 50 | 79 → 77 |
  | potion-base-8M | 210 | 35 → 22 | 47 → 45 |

  The same kinds of question about speech never had the right remark first before. Now they do 19 times of 233 with the bigger model and 14 of 210 with the smaller one.
- Two ordinary words that a busy page shares with the question can still lift that page above the answer. "text late on video" went from first to not in the first ten. A reviewer wrote a last set of questions before seeing this rule, with 60 new facts and busy pages made to cause such losses. With the bigger model:

  | Questions | Number | First, before and after | In the top five, before and after | Won and lost in the top five |
  |---|---|---|---|---|
  | All | 2,190 | 842 → 1,090 | 1,297 → 1,379 | 113 and 31 |
  | Rough ideas and other wording about a screen | 720 | 157 → 177 | 220 → 226 | 32 and 26 |
  | The hardest of those | 480 | 52 → 47 | 75 → 66 | 9 and 18 |

  Without the word bonus none of those 26 is lost, but typos and wrong words gain much less.
- A return visit to an unchanged page can move below a different page.
- A meaning-only row no longer rises above rows that have every word.
- A search for two things that were never seen together still returns the nearest moments, often without a note. The similarity of such a match is as high as that of a right answer, so no floor separates them.
- One common word still has dozens of equal answers. Ranking cannot tell which one was meant.
- Filler words and word endings are English only.

The tests are in `SearchRankingTests.swift`. `WeakMatchTests.swift` used to expect an unrelated screen above speech with the exact words. It now expects the speech first.
