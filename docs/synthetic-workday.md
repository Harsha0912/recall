# Run the synthetic workday

Use a macOS checkout with Xcode, Python 3 and the pinned Swift packages already available. Run this command from the repository root.

```sh
scripts/verify-workday.py
```

The script takes no input paths or recording options. It filters Swift Testing to `syntheticWorkday`. The test creates a temporary encrypted database with an in-memory key and removes the folder on exit. It uses no microphone, display, sound output, installed app, Keychain, model or listening socket.

## Read the result

The script prints one JSON object. It limits the Swift command to 30 minutes. Exit zero means the offline checks passed. A missing or duplicate test report, a failed test or a wrong count fails the run. Check `revision` and `dirty` before comparing reports. For local diagnostics, use `taskpolicy -b nice -n 10 swift test -j 6 --skip-update --disable-automatic-resolution --filter syntheticWorkday`. Keep the raw build log local.

The `workday-v1` fixture uses January 5, 2026 in UTC. It advances timestamps without waiting between events.

| Hour | Input | Expected keyword result |
| --- | --- | --- |
| 09:00 | Notebook draft | One screen result |
| 11:00 | Default blocked app | No result |
| 13:00 | Generated system transcript | One audio result |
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
