# Findings and compact search comparisons

On `d511f1b`, both readers passed all five synthetic tasks at every size. Newest-first findings search recovered the Delta decision missed by the oldest-first development snapshot. Grouping identical claims cut repeated previews from 1 of 7 to 0 of 6. Both Cedar authors and the corrected Beacon revision remained visible. The no-Recall control passed only the no-match task.

## Integrated baseline

These are incremental tokens per five-task round using tiktoken 0.12.0 and o200k_base. Each size has five rounds. The in-process tests measure synthetic MCP payloads and rule-based evidence checks. No model, billing, client caching or installation is involved.

| Events | History p95 | Findings reader p95 | Findings with both writers p95 |
| ---: | ---: | ---: | ---: |
| 8 | 2,876 | 1,402 | 2,581 |
| 128 | 3,003 | 1,485 | 2,669 |
| 2,048 | 3,004 | 1,482 | 2,673 |

These sessions expose different capabilities. History loads eight tools and server instructions, calls current context once and requests five hits per search. Findings loads three reader tools and server instructions, requests the default two previews and verifies five sources per round. Its reader cost excludes creating the findings. The combined column also includes both writers. Neither mode charges the synthetic seeding work. History's 2,084 schema tokens alone exceed the target of fewer than 1,500.

## History schema changes

Each row counts a complete tool definition in isolation. The total counts the serialized list once. Token boundaries at the joins make the list five tokens shorter than the sum of the rows on all three revisions.

| History tool | Original `814c7e8` | After #407 `0ba9f1b` | After #404 `d511f1b` | Change since original |
| --- | ---: | ---: | ---: | ---: |
| search | 376 | 416 | 416 | +40 |
| get_timeline | 200 | 240 | 240 | +40 |
| get_transcript | 242 | 282 | 282 | +40 |
| get_digest | 98 | 98 | 98 | 0 |
| get_web_searches | 223 | 263 | 263 | +40 |
| get_recent_activity | 278 | 318 | 318 | +40 |
| get_current_context | 127 | 127 | 169 | +42 |
| get_recent_errors | 244 | 303 | 303 | +59 |
| Complete list | 1,783 | 2,042 | 2,084 | +301 |

PR #394 added 20 tokens to each of 12 time fields. PR #393 added 19 to the recent-errors description. PR #407 kept the history list unchanged. PR #404 added 42 to current context and separately increased server instructions from 223 to 268. The fixture always requests current context, so it cannot measure any calls saved by reusing a recent session-start note.

An offline simulation removed the identical suffix starting at ` ISO 8601,` from each time description and appended it once to server instructions after ` Accepted input times:`. On `d511f1b`, this reduced the list to 1,460 tokens and raised instructions to 323, saving 569 total. Clients that omit instructions could lose format guidance. No tool definitions changed, and this simulation does not test argument accuracy.

## Shorter time guidance

The follow-up built on `a08e67e` keeps a working relative time example in each range field. The full list of formats appears once in the server instructions. Clients that omit those instructions can still use `2h` and `30m`, but may miss local clock or calendar options.

The measured history tool list fell from 2,084 tokens on `d511f1b` to 1,472 in this run. Instructions rose from 268 to 314. The two runs also differ in session note wording from #414. Using the same tokenizer and fixtures, all five tasks passed at every size with zero duplicate snippets. JSON output and the eight tool names stayed the same. This comparison does not test whether a model will pick the right time range in conversation.

| Events | Briefing | Result p95 | Incremental p95 | Full session p95 |
| ---: | ---: | ---: | ---: | ---: |
| 8 | 44 | 104 | 2,310 | 2,355 |
| 128 | 48 | 222 | 2,437 | 2,482 |
| 2,048 | 49 | 222 | 2,438 | 2,483 |

## Reproduce

The [original history baseline](mcp-context.md) used `814c7e8`. The initial 185-sample findings run used an unmerged development snapshot with oldest-first ordering. Keep that run for comparison. PR #407 supports the ranked 195-sample run with the fixture files in this change. Use a checkout containing both, with Swift dependencies and the o200k_base vocabulary cached for tiktoken 0.12.0. Run these optional commands from the repository root.

```sh
set -e
umask 077
scratch=$(mktemp -d)
RECALL_CONTEXT_COST=1 taskpolicy -b nice -n 10 swift test -j 6 --disable-automatic-resolution --filter syntheticMCPContextCost >"$scratch/history.log" 2>&1
python3 scripts/mcp_context_cost.py <"$scratch/history.log" >"$scratch/history.jsonl"
python3 scripts/mcp_compact_estimate.py <"$scratch/history.log"
python3 scripts/test_mcp_finding_cost.py
RECALL_FINDING_COST=1 taskpolicy -b nice -n 10 swift test -j 6 --disable-automatic-resolution --filter syntheticMCPFindingCost >"$scratch/findings.log" 2>&1
python3 scripts/mcp_finding_cost.py <"$scratch/findings.log" >"$scratch/findings.jsonl"
```

## Compare saved summaries

The comparison and its tests use only the Python standard library. Run these in the same shell to read the summaries in the private scratch directory. No model, tokenizer, build or network access is required at this step.

```sh
python3 scripts/test_check_mcp_cost.py
python3 scripts/check_mcp_cost.py "$scratch/history.jsonl" "$scratch/findings.jsonl"
```

The check requires one summary per size and mode, all five tasks, and the expected answer and evidence coverage. The no-Recall control passes only Elm and requires zero setup tokens, tool tokens, incremental tokens, retries and hits. A single duplicate exceeds the 5% target on these small pages. The check rejects duplicates, false Elm hits, stale or replayed findings, scope leaks and fewer than five evidence calls. It requires fewer than 5,000 incremental tokens at p95 and at most 250 briefing tokens. Findings must load fewer than 1,500 schema tokens, keep preview results within 500 tokens and use at most 100 tokens for median contribution arguments. Timing varies with system load and has no pass threshold.

## Compact text simulation

The offline renderer reuses each original hit, in order, with its UTC date and minute, kind, app, window title and snippet. A URL would add its host. Empty results render as "No results." This estimate drops the mode, keyword fallback warning, explicit time zone and seconds. All test times fall on whole minutes. There are no URLs, audio entries or end times in this set. The renderer cannot preserve full URLs, stream or end times. It does not measure a client, a shipped format or answer quality after formatting.

| History records | JSON p50 / p95 | Estimated compact p50 / p95 | JSON per five results | Estimated compact per five results |
| ---: | ---: | ---: | ---: | ---: |
| 8 | 99 / 104 | 45 / 50 | 388 | 173 |
| 128 | 101 / 222 | 47 / 117 | 511 | 245 |
| 2,048 | 101 / 222 | 47 / 117 | 511 | 245 |

## Earlier development failure

The default two-hit page lost the Delta decision at both larger sizes. Older lunch orders filled both slots. These runs cost less in part because the reader skipped an evidence request. Atlas repeated one claim from two sources at each size, or 1 of 7 hits. No repeated ID, stale correction or out-of-scope record appeared. The original history search passed all five tasks at all three sizes with a five-hit limit.

| Events | Passed | Preview p50 / p95 | Evidence calls / tokens | Incremental p50 / p95 | Contribution p50 / p95 | Both writers | Combined p50 / p95 |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 8 | 5/5 | 194 / 215 | 5 / 495 | 1,541 / 1,541 | 45 / 49 | 1,198 | 2,739 / 2,739 |
| 128 | 4/5 | 201 / 258 | 4 / 383 | 1,464 / 1,467 | 45 / 48 | 1,158 | 2,622 / 2,625 |
| 2,048 | 4/5 | 200 / 261 | 4 / 387 | 1,482 / 1,483 | 43 / 51 | 1,168 | 2,650 / 2,651 |

The reader loaded 225 schema tokens and 15 instruction tokens. The two writers loaded 400 tokens together. No preview exceeded 262 tokens. Each size had 25 search calls.

## Ranked findings on `d511f1b`

The same scorer read 185 initial and 195 integrated findings samples. The ten extra calls verified the Delta source in all five rounds at each larger size. The integrated run had no repeated ID, stale revision or Elm leakage. The highest preview cost was 246 tokens.

| Events | Passed | Preview p50 / p95 | Evidence calls / tokens | Incremental p50 / p95 | Contribution p50 / p95 | Both writers | Combined p50 / p95 |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 8 | 5/5 | 108 / 198 | 5 / 476 | 1,402 / 1,402 | 44 / 52 | 1,179 | 2,581 / 2,581 |
| 128 | 5/5 | 109 / 246 | 5 / 496 | 1,484 / 1,485 | 47 / 50 | 1,184 | 2,668 / 2,669 |
| 2,048 | 5/5 | 109 / 240 | 5 / 493 | 1,482 / 1,482 | 44 / 50 | 1,191 | 2,673 / 2,673 |

Grouping applies to exact claims by the same author for readers with evidence access. Each of the 15 Atlas searches exposed one of two original source IDs. The score verifies that source. Independent access and deletion for the other source need separate checks. The corpus puts the decision near the end of history. A newer batch of unrelated mentions could still push an older decision off the first page.

| Events | Initial search ms p50 / p95 | Integrated findings ms p50 / p95 | Integrated findings range in ms |
| ---: | ---: | ---: | ---: |
| 8 | 4.77 / 7.29 | 4.79 / 9.78 | 1.23 to 14.72 |
| 128 | 4.19 / 6.04 | 3.52 / 5.93 | 0.70 to 7.84 |
| 2,048 | 3.79 / 9.28 | 4.73 / 7.10 | 2.71 to 7.89 |

The runs used separate debug builds under background scheduling. An earlier ranked run reached 27.74 ms at p95 for 2,048 events. Scheduling and run-to-run variation prevent a speed comparison.

## Findings session

Each size uses a fresh encrypted database. Older records enter first. The eight recent events include two separate Atlas observations, a wrong Beacon interpretation corrected against its original source, two Cedar proposals from different authors and two Delta notes. The correction leaves seven current findings. One extra Elm record in another project tests scope. One Atlas request repeats with the same ID to check idempotence.

The reader runs five rounds of the same five tasks. Each query uses the default first page, with no cursor retry. The reader expands the first instance of each distinct preview except lunch orders and Elm. This fixture-specific policy limits the comparison to these five tasks. A hit needs the expected claim and a verified source, author and revision. The Swift fixture checks the original against the registered text and removes the source text before logging. The scorer reconstructs its token cost from the known synthetic prefix and verified claim. It reports repeated previews separately from repeated IDs, stale revisions and Elm leakage.

The incremental estimate counts the reader's advertised schemas and instructions once, plus all search and evidence requests and responses in one round. There is no briefing. The session estimate adds the five prompts and short deterministic answers, with unknown for missed claims. The writer total counts both writers' startup, seven creates, one correction and one retry. The combined total adds that setup and writing work once to one reader round. Noise generation and permission setup are fixture work. The contribution budget covers arguments only. Search latency covers MCP request handling only. IDs and cursors vary between runs. Flags identify budget misses or lost answers and evidence.
