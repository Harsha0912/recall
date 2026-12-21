# Ask a question on the search-day fixture

This compares the raw question with bounded variants on the fictional day in `bench/search-day/`. It uses a new encrypted database with an in-memory key, no model, no recording and no installed app. The answer key stays with the scorer.

```sh
set -euo pipefail
evidence=$(mktemp -d)
git rev-parse HEAD > "$evidence/revision"
RECALL_ASK_BENCH=base taskpolicy -b nice -n 10 swift test --disable-automatic-resolution -j 6 --filter askBenchSearchDay > "$evidence/base.log"
for variant in search-question search-query search-terms ask-question ask-query; do
  grep "^ASK_BENCH $variant " "$evidence/base.log" | cut -d' ' -f3- | python3 -I -B scripts/score_search_day.py base
done
```

| Variant | Tool | Text sent |
| --- | --- | --- |
| search-question | `search` | The question as written |
| search-query | `search` | The hand-written query |
| search-terms | `search` | Only the words `ask` keeps from the question |
| ask-question | `ask` | The question as written |
| ask-query | `ask` | The hand-written query |

Each call asks for five results and runs five times. The reported time is the median per question, through the in-process MCP handler. `ASK_COST` lines give reply bytes, the weak flag and the number of results. For `ask` they also give `lookups` (full-text lookups), `meaning` (meaning searches) and `checks` (rows read again before replying), counted on one extra call outside the timing. The test pins the clock after the fixture day in UTC.

Set `RECALL_ASK_BENCH_MODEL` to a local folder that already holds the heavy-tier model to index the fixture and turn on meaning search. The test never downloads a model, and `ASK_ENGINE` names the model used, or `none`.

Set `RECALL_ASK_BENCH_NOISE` to a row count to add generated screen and speech rows with common words from before the fixture day. In that mode the test prints `ASK_NOISE_ROWS` instead of `ASK_BENCH`. Each noise row keeps its position under an opaque `noise-` ID, and each row carries the reply's weak flag. Score it with the noise-aware scorer, never with `score_search_day.py`:

```sh
grep "^ASK_NOISE_ROWS ask-question " "$evidence/noise.log" | cut -d' ' -f3- | python3 -I -B scripts/score_ask_noise.py base
python3 -I -B scripts/test_score_ask_noise.py
```

A noise row ahead of the target lowers its rank, and any noise row returned for a no-answer question fails it. `weak_excused_negatives` reports separately whether such a reply was marked weak. The generated vocabulary is small and repeats question words, so this is a stress check, not a realistic library. Run the `held` split only after a candidate is frozen and reviewed, and never twice for the same claim.

## Where the time goes

A profile of `ask` on this fixture shows most of a call is the full-text lookups of the word stages, then rendering and masking the results. Building date formatters once per reply and rendering each result once are kept, because they change no output. Two lookup reductions were measured and not kept. Skipping the all-but-one-word stage after a result with every word saved little for raw questions and dropped relevant partial matches from the other source. Running each stage as one OR lookup cut the lookups but was slower with 20,000 noise rows and moved a hand-query result. Skipping SQLite's excerpt function in the lookups is kept. In alternating runs of the previous and new builds, every variant returned the same records in the same order, on the fixture alone and with 20,000 noise rows, and reply bytes did not change. Timed in one process and interleaved, the lookup itself took 7 to 45 percent less time with short and long rows. At the benchmark level the difference stayed within host noise. `ask` remains slower than one hand-written `search` call.
