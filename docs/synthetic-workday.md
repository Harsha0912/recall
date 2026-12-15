# Run the synthetic workday

Use a macOS checkout with Xcode, Python 3 and the pinned Swift packages already available. Run this command from the repository root.

```sh
scripts/verify-workday.py
```

The script takes no input paths or recording options. It filters Swift Testing to `syntheticWorkday`. The test creates a temporary encrypted database with an in-memory key and removes the folder on exit. It uses no microphone, display, sound output, installed app, Keychain, model or listening socket.

## Check a synthetic speech transcript

By default, the 13:00 event uses fixed text (`transcript_input` is `fixed`). To check a recognizer's output, use only the synthetic `included` clip from `bench/voice_fixtures.py`. Run recognition separately. Pipe its plain transcript to the runner.

```sh
scripts/verify-workday.py --included-asr-stdin < included-transcript.txt
```

Supply one ASCII line of at most 128 bytes, including any line ending. The eight words must match the fixture in order, ignoring case, commas, periods, and spaces. Other input fails before Swift starts. Keep the transcript local.

Check for `transcript_input` equal to `included_asr_stdin`, `offline.included_asr_words` equal to 8, and `status` equal to `pass`. Both search interfaces must return the transcript with its original case and punctuation. The blocked marker must still yield zero hits. The runner cannot verify the transcript's origin. It lists `asr` under `skipped` because it runs no recognizer.

## Read the result

The script prints one JSON object. It limits the Swift command to 30 minutes. Exit zero means the offline checks passed. A missing or duplicate test report, a failed test or a wrong count fails the run. Check `revision` and `dirty` before comparing reports. For local diagnostics, use `taskpolicy -b nice -n 10 swift test -j 6 --skip-update --disable-automatic-resolution --filter syntheticWorkday`. Keep the raw build log local.

The `workday-v1` fixture uses January 5, 2026 in UTC. It advances timestamps without waiting between events.

| Hour | Input | Expected keyword result |
| --- | --- | --- |
| 09:00 | Notebook draft | One screen result |
| 11:00 | Default blocked app | No result |
| 13:00 | Fixed or supplied system transcript | One audio result |
| 17:00 | Notebook summary | One screen result |

- `storage_and_exclusion` equals one when the capture pipeline reports the expected blocked app and storage contains two screen moments and one transcript.
- Divide `search_correct` and `mcp_correct` by `queries` for each interface's accuracy. Each positive query requires one match with the expected time, source and text. The blocked query requires an empty success on both interfaces.
- `excluded_hits` counts hits for the blocked marker across both interfaces. Any hit fails the run.
- `missing_events` counts allowed events with no keyword result. The test skips live capture gaps.
- `elapsed_us` and `cpu_us` cover database setup through search and checks. `test_process_peak_rss_bytes` covers the lifetime of the Swift test process, including its runtime. These single-run diagnostics exclude compilation and give no estimate of daily recording cost.

The test injects screen snapshots into the capture pipeline and inserts a transcript after the speech recognition step. MCP uses the in-process JSON-RPC handler. The `skipped` list identifies untested live behavior.

## Related checks

| Existing tool | Separate coverage |
| --- | --- |
| `scripts/test_mcp_stdio.py` | CLI transport and tool discovery |
| `scripts/measure-resources.sh` | Process resource sampling |
| `scripts/verify-sleep-cycle.sh` | App lifecycle with a test app and separate data |
| `scripts/search-page-selection.test.mjs` | Search page selection |
| `Tests/RecallBench` | Component timings |
| `bench/voice_fixtures.py`, `bench/run_asr.sh` | Voice fixtures and speech recognition experiments |

The workday script starts none of these checks.

## Verify a candidate offline

Run from an isolated macOS checkout with Python 3.10 or newer, Xcode and the pinned Swift packages already cached. Use a Python environment with tiktoken 0.12.0 and o200k_base already cached for the full run. Keep the report outside the checkout. Each command prints one JSON object. Require both exit zero and `status` equal to `pass`.

```sh
python3 -IB scripts/verify_offline.py fast
evidence=$(mktemp -d)
python3 -IB scripts/verify_offline.py full > "$evidence/candidate.json"
```

Fast permits a dirty working tree and reports that fact. It checks the fixed synthetic workday, the base [search day](../bench/search-day.md), message guidance and timed screen privacy. Full requires a clean candidate and checks the revision and fixture digests again at the end. It adds a separate held-out search run, timed reader reload, synthetic paired PCM replay, word-grader controls, MCP history and findings session costs and default JSON preview costs. Use the full run only after freezing the candidate.

The runner calls the same `paired` function as `scripts/score_search_day.py --paired`. The parent hashes the answer key alongside the fixtures and scores the results. The child sandbox denies reads of the checkout’s `truth.json`. No answers are passed to Swift or copied into the report. Both paths must meet the search-day thresholds on each split, including every empty control. Ranks reflect all reported hits. Median and maximum latency include only correct first hits. The Swift stage times include build overhead. The runner requires 28 history and 65 finding samples per fixture size. It checks five rounds of paired default and explicit-limit calls, 25 pairs per quality size and 15 stress pairs. The existing MCP cost gates apply, including the advisory history schema target. Token counts cover the separate synthetic cost fixtures, not the search-day queries.

Swift runs at background priority with six jobs and a 30-minute timeout per stage. Python controls and cost scorers have 60 and 90 seconds per invocation. macOS does not allow nested sandboxes. The runner uses one outer sandbox for SwiftPM, the test processes and the Python checks. It passes SwiftPM `--disable-sandbox` inside that boundary to avoid a second sandbox during manifest evaluation. The outer profile permits loopback for the disposable server tests, blocks other outbound IP connections and restricts writes to the build, temporary and cache locations. Git may use only local files. Missing dependencies, unavailable tokenizer cache, missing test reports and timeouts fail the command. The runner clears inherited Recall switches and disables embedding models. Hybrid quality remains unmeasured. The message and word controls exercise graders. PCM replay measures saved synthetic markers. These results cannot establish recognition, hardware capture, playback, rendered UI behavior or agent answers.

Run the orchestration controls without Swift or a tokenizer using `python3 -IB scripts/test_verify_offline.py`. They inject synthetic child output, including successful exits with wrong hits, missing rows, invalid scores and incomplete reports.
