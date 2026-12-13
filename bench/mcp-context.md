# MCP context cost

The eight JSON tool definitions alone used 1,783 tokens on `814c7e8`. They exceeded the proposed schema budget. All five synthetic tasks passed at each size. Without Recall, only the no-match task passed, with 42 session tokens and zero incremental cost.

| Records | Hits | Context tokens | Result tokens p50 / p95 | Incremental tokens | Session tokens | Search ms p50 / p95 | Search ms range |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 8 | 7 | 44 | 99 / 104 | 2,530 | 2,575 | 3.37 / 6.35 | 0.97 to 6.52 |
| 128 | 10 | 48 | 101 / 222 | 2,657 | 2,702 | 4.71 / 13.91 | 1.91 to 21.91 |
| 2,048 | 10 | 49 | 101 / 222 | 2,658 | 2,703 | 11.26 / 27.09 | 3.26 to 171.07 |

No duplicate snippets appeared. Instructions used 223 tokens. The context request used 11. Search calls used 16 at the median and 17 at p95. Session token counts were identical across five trials at each size. Instructions and context depend on the local time zone.

Each latency row covers 25 calls in the first debug run. The clock wraps request handling only, including search and JSON encoding. It excludes database setup and transport. The run included first calls and warm repeats under background scheduling and concurrent load. The spread prevents a reliable speed comparison. Accuracy and evidence scores describe a rule-based reader of short synthetic notes. They cannot predict model performance on real histories.

## Reproduce

Use macOS with the Swift dependencies, Python 3.10 or newer, tiktoken 0.12.0 and the o200k_base vocabulary already cached. Run from the repository root.

```sh
log=$(mktemp)
RECALL_CONTEXT_COST=1 taskpolicy -b nice -n 10 swift test -j 6 --disable-automatic-resolution --filter syntheticMCPContextCost >"$log" 2>&1 &&
python3 scripts/mcp_context_cost.py <"$log"
```

The test creates a temporary SQLCipher database with an in-memory key. The in-process client calls MCPServer.handle with the production search service and no embedding engine. It starts no listener and needs no recording or model. The test checks row counts and rejects RPC and tool errors. The scorer rejects missing trials, changed budgets and unstable scores.

## Session

One session has five prompts. The control sees no Recall data and answers unknown. The JSON client loads the complete tool list and server instructions once, calls get_current_context once and searches each project name with a five-hit limit. Each size adds older records to the same history. Every sixteenth extra record mentions Delta. Each size repeats the five searches five times in order. No retries or prompt cache discounts apply.

The scorer counts the tool list as compact sorted JSON, each call's name and arguments together, and the returned text as delivered. Incremental tokens include setup, the optional context call and five searches. Full session estimates also count the prompts and deterministic answers. They exclude transport envelopes, client templates, hidden reasoning and repeated billing for prior turns. The tokenizer measures text only. No model or paid client ran.

The scorer extracts facts from snippets. An explicit correction wins. Multiple distinct answers without a correction mean conflict. A task passes when the answer and source agree. The source must match the app, title and timestamp of either Atlas handoff, the Beacon correction, both Cedar proposals or the Delta decision. Elm requires an empty result. Duplicate hits repeat a snippet within a query after removing case, highlight marks and outer whitespace.

## Proposed checks

Flag any loss of a passing answer or its evidence, any spurious Elm hit, or duplicates at or above 5% of hits. Flag a loaded schema at or above 1,500 tokens, a briefing above 250, or a session at or above 5,000 incremental tokens. For future knowledge tools, check a default search against 500 tokens and a typical contribution against 100. Budgeted retrieval, compact formatting and automatic briefings require separate runs.
