# Find a moment in a busy generated week

People half remember things: one word, two words, a typo, one wrong word or a different wording. This benchmark asks those questions about a made-up week and checks where the right moment lands. It complements [search day](search-day.md), which is small and asks clean questions.

## The weeks

`scripts/make_search_week.py` writes one JSON file from a style and a seed.

| Style | Screens | Speech | Use |
| --- | --- | --- | --- |
| `work` | Pages from templates, revisited with small changes, with menus and shared words | Meetings and dictation. Part of the call is also saved from the microphone, sometimes misheard | Tuning |
| `held` | This repository's decisions at a fixed commit, read by scrolling, plus growing chats and a terminal | Long talks read from the same prose, with short remarks between | Was held out for the first version. Now tuning |
| `club` | The README and architecture notes the same way, plus inboxes that hold the words of many questions on unrelated lines | As above | Was held out for the second version. Now tuning |
| `final` | Other documents and other facts, built like `club` | As above | Was held out for the third version. Now tuning |

The facts are in `bench/search-week/work.txt`, `home.txt`, `club.txt` and `street.txt`: what was said, what was shown, the question in other words, a query with one wrong word and a query with the right words. The last two add a short rough idea. One and two word questions are built from a random moment by taking its two longest words. Some questions have no answer.

All styles but `work` need full Git history. Names and addresses are removed from the prose.

## Run it

```sh
python3 -B scripts/make_search_week.py work 4 /tmp/week.json
RECALL_SEARCH_WEEK=/tmp/week.json RECALL_SEARCH_WEEK_OUT=/tmp/result.json swift test -j 6 --filter generatedSearchWeek
python3 -IB scripts/score_search_week.py /tmp/week.json /tmp/result.json
```

This runs keyword search only. For the default mixed search, set `RECALL_SEARCH_WEEK_VECTORS` to a file with one record per text: the first 16 bytes of the SHA-256 of `document` or `query`, a newline and the text, then 384 signed bytes. Compute them with the pinned bge-small-en-v1.5 model, with its query prefix on questions. For the smaller potion-base-8M model, use 256 signed bytes, no prefix and `RECALL_SEARCH_WEEK_MODEL=small`. The test stops if any text is missing.

Pass two results to the scorer to see what changed, question by question.

## Read the result

- **first** and **top five** count a moment that shows the same evidence, such as another view of the same page with the same lines, or the same sentence from the other audio stream. **exact** counts only the sampled moment.
- **right but warned** counts right answers in the top five of a page that carried the weak match note.
- **no warning** counts questions with no answer that still returned results without that note.

Many one-word questions have dozens of equally good moments, so no ranking can answer them all. Compare two runs on the same file. A set is spent once somebody has tuned on it or read its misses. Write new facts before the next final comparison, or better, let somebody else write them. Generated weeks cannot show how often search works on real history.
