# Run the offline labs

Use a clean Git checkout on an Apple silicon Mac with Xcode 26 or newer. The checkout needs its pinned SwiftPM packages and binary artifacts in `.build`. If you need to prepare a new checkout, `swift package --force-resolved-versions resolve` is a separate step that can use the network. The labs run offline.

From the repository root, run one command. With no argument it runs all five labs.

```sh
scripts/labs.py
scripts/labs.py onboarding
scripts/labs.py search
scripts/labs.py meeting
scripts/labs.py reliability
scripts/labs.py replay
```

Each invocation prints one JSON object. To keep a receipt outside the checkout, use `receipt=$(mktemp -t recall-labs) && scripts/labs.py all > "$receipt"`.

The runner selects tests by module, suite and function. It starts one `swift test` command with six build jobs and serial tests. Some SwiftPM versions run each test target in its own process, so one command can print several test runs. The first build can take longer. It uses a temporary home, generated data and in-memory keys. It blocks network connections and removes its temporary directory after the run. SwiftPM keeps its build cache.

## What runs

| Lab | Swift tests | Cases including arguments | What the result covers |
| --- | ---: | ---: | --- |
| [Onboarding](first-run.md) | 57 | 80 | Simulated first and returning launches, offscreen setup controls, a local answer matched against an in-process MCP search, missing access and client profiles |
| [Search and memory](../bench/search-memory.md) | 1 | 1 | 62 base observations across local search, MCP and a microphone transcript window before and after delayed data |
| [Meetings](meeting-lab.md) | 1 | 1 | Five generated conversations, including a gap, ambiguous voices and competing offers to do the same work |
| [Reliability](../Tests/RecallStorageTests/OfflineReliabilityTests.swift) | 23 | 35 | An encrypted database copy, simulated media storage, interrupted work, retry and client reconnection |
| [Replay](../Tests/RecallAppTests/TimelineOpeningTests.swift) | 17 | 18 | Opening a found moment, the first Right Arrow tap, a drag that ends at the pointer, zoom buttons, changed or missing media, withdrawn access and Back to Quick Search |

Three tests with 13 cases cover registration in both onboarding and reliability. Running all five together executes **96 distinct tests and 122 Swift cases**. The separate search observations and meeting scores measure what those tests returned. Controls never count as product cases.

## Read a result

| Exit | Status | What to do |
| ---: | --- | --- |
| 0 | `pass` | Every selected test and measurement passed. Check the exclusions before using the result. |
| 1 | `fail` | A direct expectation failed or the scorer found a wrong result. Check `failed_tests` and `score` in the affected lab. |
| 2 | `inconclusive` | A prerequisite or evidence is missing, the source changed, or a check could not finish. Read `reason`, `unscored_errors` and `missing_or_wrong_count`. |

For a verified checkout, a measured failure takes priority over an incomplete lab. Read the individual entries in `labs` for the other outcomes. A test in `skipped_tests` contributes zero cases and leaves its check inconclusive. Other tests keep their results.

When the output holds several test runs, each must be complete, agree with its own summary and contain tests from one target only. A target may appear once. A repeated, nested, mixed or unfinished run leaves the whole batch inconclusive. A missing run leaves only the labs that needed its tests inconclusive. Each measurement must appear in the run of the test that produced it, or after that run and before the next one starts.

The search, meeting and database restore tests each produce a measurement. If a driver fails without a usable measurement, its result is inconclusive. A valid wrong answer fails even when Swift exits successfully.

A thrown error alone cannot tell us whether the fixture or the product failed. The report keeps that test in `unscored_errors`. A failure to create a simulated key event also leaves the shortcut untested. If the checkout changes during the run, the command returns 2 and retains any earlier verdict in `unverified_status`.

The receipt includes the commit, tree, environment, conditions, cleanup and exclusions. `swift_batch.selected` lists the full test IDs. Each lab lists the observed signatures and case counts in `test_ids`. A parameterized test needs the exact inputs in [the case list](../scripts/lab_cases.py). Reconnection checks both clients at 1, 60, 299, 300 and 301 seconds. Missing, repeated or substituted arguments invalidate the count. Each reported failure must also match a case that started.

`swift_batch.duration_ms` includes build time. `test_ms` adds the reported Swift test durations for each lab, so shared tests contribute to both totals. Search peak memory covers the whole test process. For comparisons use the same lab, test IDs, fixtures, machine and build state on both revisions. Run search alone for a comparable process peak. Use the separate [search comparison](../bench/search-memory.md) for the held search fixture.

## What recovery means

The database test saves a generated moment, makes a backup and writes a later moment to the original. It opens a copy in another directory with the original in-memory key. The restored search must return the exact saved moment and omit the later one. Other checks simulate a partial copy, a missing or wrong key, too little space and deletion during restore.

The [media checks](../Tests/RecallKitTests/MediaArchiverTests.swift) use scripted responses. The backup path can count an existing name without verifying its contents. Offload checks the listed copy again before removing local media. Download checks the bytes before replacing a missing file. The [client checks](../Tests/RecallKitTests/AIAppSetupTests.swift) use disposable profiles and a fake command. A stale registration must never verify the replacement.

Replay uses generated moments in a temporary database, silent sound and windows kept off screen. It checks the playhead, not a picture of the frame.

This covers generated state only. It leaves device permissions, real recording, speech recognition, actual client connections, provider behavior, recovery of lost keys and restoration on a clean device unverified.

## Check the checker

```sh
/usr/bin/python3 -IB scripts/test_labs.py
```

This runs Python controls with generated answers and transcripts. It exercises wrong hits, a missing hit, a stale result, damaged scores, skipped and duplicate tests, and missing or inconsistent counts. It does not compile Swift or run the product.

For independently verified CI jobs, [the log reader](../scripts/lab_ci.py) covers the first four labs. CI runs two replay pointer tests in a separate serial test run, so replay has no CI reading. The reader accepts the first non-app and final app Swift outputs as two complete strings in `extract(core, app)`. Remove the CI timestamps first. Verify the checkout, job, successful exits and complete logs separately. Run the [search controls](../scripts/test_score_search_memory.py) on the same revision.

The reader checks group membership, case counts and the restore, meeting and base search measurements. It grades a held search record separately in `held_search` when present. It returns separate observations and raises `Inconclusive` for missing required evidence. It cannot authenticate a log or establish a fresh offline run.

Parallel CI output can mix a command's message into a Swift test record. The reader reports a case in `rejoined_case_starts` only when both pieces of `started.` are present on adjacent lines and the intervening message also appears on its own in the same group. The test name and inputs must be intact. The reader ignores damaged argument records for unrelated tests. The offline command runs serially and accepts no such repairs.
