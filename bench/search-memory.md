# Search and memory lab

Can a search find the original proposal, the decision and a later correction? Does a new microphone check still work when the transcript arrives late? These two short fixtures exercise Quick Search and the in-process MCP handler against the same temporary encrypted database. Each run uses a new in-memory key and fictional text. It needs no model, recording, account, server or installed app.

## Run a comparison

From a checkout with the pinned dependencies available, save the revision and a separate log from each test. Run the scorer only after a successful Swift exit. Each test runs the same scorer internally so a wrong result fails the regular test suite.

```sh
set -euo pipefail
evidence=$(mktemp -d)
git rev-parse HEAD > "$evidence/revision"
taskpolicy -b nice -n 10 swift test --disable-automatic-resolution -j 6 --no-parallel --filter syntheticSearchMemory > "$evidence/base.log"
/usr/bin/python3 -IB scripts/score_search_memory.py < "$evidence/base.log"
```

Freeze a candidate before comparing it with the second fixture. It changes the names, tasks, wording and language. Once seen, treat these cases as regression coverage and use fresh examples for claims about unseen questions.

```sh
taskpolicy -b nice -n 10 swift test --disable-automatic-resolution -j 6 --no-parallel --filter heldSearchMemoryAndControls > "$evidence/held.log"
/usr/bin/python3 -IB scripts/score_search_memory.py --held < "$evidence/held.log"
/usr/bin/python3 -IB scripts/test_score_search_memory.py
```

Compare the same split and fixture digest on both revisions. Keep both logs, the scorer output and any local changes with the revision. The Swift test emits one `SEARCH_MEMORY_V1` record per fixture. The Python scorer verifies the fixture digest and requires each request exactly once. It matches the returned time, screen app or speech stream, and SHA-256 of the complete snippet after removing search highlighting. The search clients receive no expected results. Keep the two fixture logs separate.

## What counts

Both paths use keyword search. Quick Search asks for 40 results with its normal last-word prefix behavior. MCP requests five. Each makes 15 searches before and after a delayed write. MCP also calls `get_transcript` with `micOnly` and a fixed one-minute UTC window in each phase. All 62 results must match, including empty responses.

| Requests | Required evidence |
| --- | --- |
| q01 | The topic alone must surface both the proposal and decision. Record the decision's rank in each phase. Either order is valid. |
| q02–q03 | Ask separately for the proposal and final decision. Only the requested evidence may appear. A later identical copy of the proposal counts once and cannot displace the decision. |
| q04–q05 | Preserve the old approval for an explicit historical lookup. Find the replacement or withdrawal for the revised request. |
| q06–q09, q15 | Separate earlier mic speech, system audio, a late retest and the screen after sync. The last two appear only after insertion. The mixed query must retain every available source. |
| window | The first microphone-only call must be empty despite an older success and system speech inside the window. The second must contain only the late retest, including its qualification. |
| q10–q14 | Quick Search sees a local-only app that MCP must omit. A deleted row, an event skipped at ingestion and an absent phrase must all miss. An unrelated maintenance query must hit. |

Exit 0 means pass. Exit 1 means the evidence contains a miss, an extra or duplicate result, or a wrong source, time or snippet. Exit 2 means inconclusive evidence, for example a missing request or mixed logs. The control tests deliberately inject these faults. A failed Swift command invalidates the run regardless of scorer output.

`first` and `top5` count only single-target requests. A rank of two on a topic search still means the decision was second. Every returned row is checked for duplicates and unexpected evidence, including rows past five. The timers cover each call through return and include JSON decoding on MCP. Median and maximum times use correct requests only. Peak RSS covers the whole test process. Compare repeated runs of the same path in isolation under similar load.

This measures retrieval of existing text. It does not test capture exclusions, recognition, live sharing, UI rendering, transport or answer generation. Use the [search-day benchmark](search-day.md) for keyword and hybrid comparisons and its separate relevance thresholds.
