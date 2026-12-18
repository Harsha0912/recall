# Compare retrieval on one fictional day

The native panel and an MCP client should find the same source. This benchmark separates finding it from interpreting the evidence. Use only the synthetic inputs in `bench/search-day/`. Keep the answer key out of the search process.

## Fixture v1

Load `day.json` into an empty disposable store. Event times are UTC seconds. Save screen text with the supplied title and app. Save audio as a one-second system transcript. There are no audio bytes or screenshots. Skip paused and excluded events at ingestion. Save and delete the two deleted observations. Remove the superseded transcript before adding its replacement at the same time. Verify the final 32 screen and seven transcript rows by identity, time and content. The fixture uses one line per observation. A clean retrieval test cannot establish that capture exclusions or media deletion work in the real app.

Use `requests.json` for the baseline. For a fixed-query run, send each query unmodified without a date filter. For an agent run, show the question alone and record all queries and returns separately. Keep the selected revision, data, index, result limit and mode constant. Identify fallback to lexical search. Run the untouched `held.json` cases only after freezing the candidate. Never pass `truth.json` to either client.

## Run the offline comparison

The Swift test creates one encrypted temporary database with an in-memory key. By default it calls the panel search service and MCP handler in process with meaning search unavailable. The panel requests a result limit of 40 and uses its normal prefix and speech grouping rules. MCP requests five results. Both report the complete result order. The scorer uses all rows for safety and duplicate checks and the first five for ranking. Before scoring, the test checks source text or a matching excerpt at each returned time. The test reads the input files only. The Python scorer reads the expected answers separately.

From the repository root, use a disposable directory for the two result lines. Run the scorer only if the Swift test exits successfully.

```sh
set -euo pipefail
evidence=$(mktemp -d)
RECALL_SEARCH_DAY=base taskpolicy -b nice -n 10 swift test --disable-automatic-resolution -j 6 --filter syntheticSearchDay > "$evidence/base.log"
grep '^SEARCH_DAY ' "$evidence/base.log" | python3 -IB scripts/score_search_day.py base --paired
```

After freezing the candidate, repeat with `held` for the environment variable, log prefix and score command. A successful Swift run verifies the calls completed. Use the separate scorer exit code to judge relevance. Record the revision and changes with the two logs. A compiler error, failed test or missing row invalidates the run.

The panel runs first on each query. Its timer stops when the service returns, before identity checks. The MCP timer includes decoding and checking the excerpt against its source. Compare each path against its own baseline. The client order and different timer boundaries preclude a direct speed comparison. Measure rendered panel latency, cold stdio startup, the default preview, tokens, and time to reach the actual frame or audio separately. Never use a personal installation for this test.

## Compare installed models

Leave `RECALL_SEARCH_DAY_MODEL` unset for the keyword baseline. To measure hybrid search, repeat the same commands with `RECALL_SEARCH_DAY_MODEL=light` or `RECALL_SEARCH_DAY_MODEL=heavy` before `taskpolicy`. Use a separate evidence directory for each configuration. The selected model must already be installed in Recall’s models folder or the directory set by `RECALL_MODELS_DIR`. The test disables model downloads, checks that all 32 screens and seven transcripts were indexed, and fails if either path falls back to keywords.

Keep the `SEARCH_MODEL` line and any `SEARCH_WEAK` lines with the log. A weak warning means the service returned potentially unrelated matches. The scorer still counts every returned hit, including hits on negative controls. Only pipe the two `SEARCH_DAY` lines to the scorer.

## Score

Map hits back to event IDs using persistent row identity and verify their timestamp and kind. Keep all returned IDs in order without padding, removing duplicates or sorting. For the rank comparison use the first five from each path. Audit any additional results for exclusion, deletion and stale records separately. Accept a completed empty search for a negative control. Treat a failed, skipped or interrupted request as missing evidence.

The trusted client adapter must check response success, identities and complete ordering before setting `complete` to true. Bind a separate run record to the revision, fixture digest, mode, query and returned sources. A hand-written report alone cannot demonstrate that the client ran. Reject partial, failed or cancelled results, including empty error fallbacks. Durations must be positive and at most one hour.

Feed a UTF-8 JSON list on standard input. Each object has exactly the fields in this shape.

```json
{"id":"q01","hits":["e01","e02"],"ms":8.7,"complete":true}
```

```sh
python3 -I -B scripts/score_search_day.py base < baseline.json
python3 -I -B scripts/score_search_day.py held < held-results.json
python3 -I -B scripts/test_score_search_day.py
```

Exit 0 means at least 90% top one and 95% top five on positive questions, all negative controls empty, and no protected, stale or repeated event in the supplied results. Exit 1 reports a miss. Exit 2 indicates invalid evidence. The 13 positive baseline questions require 12 top-one and 13 top-five matches. All six positive held-out questions must rank first to reach 90%. Report the counts and which queries changed.

Each baseline path also reports `presentation`. Compare `strict_top1` with `top1_or_adjacent`. Only q12 can add one point. The decision ranks first (`first`), follows the repeated proposal e19 immediately in positions one and two (`adjacent`), or misses (`miss`). For grouped output, list visible sources in reading order. A collapsed count alone cannot establish that the decision was shown. These scores measure returned order. Check the rendered preview separately. Ranks, timing, release thresholds and held-out scores stay unchanged.

## Evidence and timing

Record query start through final ordered rows, including debounce where applicable. Report latency only on correct first hits. Record cold startup, tool payload and response tokens, targeted expansion, time to visible evidence, clicks and scrolling separately. Compare the median, slowest and run-to-run spread across repeated runs under comparable load. Measure the rendered view separately from a model snapshot. These text fixtures cannot prove a frame contains the words or that the first word plays.

For question-only runs, inspect the answer against the allowed conclusion, cited event and timestamp. Count unsupported actions, incorrect sources, missing claims and honest abstentions separately. A visible thread alone cannot establish a read or send. A suggestion does not show approval. The numeric scorer does not grade prose or verify playback.
