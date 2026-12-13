# Default MCP search cost

History search without a `limit` still ranks up to 20 hits. The MCP server masks the result and returns the original JSON when it fits 480 UTF-8 bytes, including escapes. Otherwise it adds a note explaining how to repeat the query with `limit=20` and keeps as many complete hits in rank order as fit. If the first hit alone is too large, it can omit optional metadata and shorten the snippet at a character boundary, keeping redaction markers whole. Kind, timestamps and audio stream stay intact. Explicit limits up to 100 retain the ordinary response. This change is confined to MCP and leaves the [five-hit session benchmark](mcp-context.md) separate.

Use the existing offline environment with tiktoken 0.12.0, the cached o200k_base vocabulary and cached Swift dependencies. Run from the repository root.

```sh
set -e
umask 077
python3 scripts/test_mcp_default_search_cost.py
taskpolicy -b nice -n 10 swift test -j 6 --disable-automatic-resolution --filter defaultSearch
log=$(mktemp)
RECALL_DEFAULT_SEARCH_COST=1 taskpolicy -b nice -n 10 swift test -j 6 --disable-automatic-resolution --filter syntheticMCPDefaultSearchCost >"$log" 2>&1
python3 scripts/mcp_default_search_cost.py <"$log"
```

Each default call sends only `q`. The next call repeats it with `limit=20`. The synthetic server falls back to keyword search because it has no embedding engine. The scorer checks each control hit against the seeded timestamp, kind, app, title and exact snippet. It rejects missing, fabricated or unstable evidence and checks that previews follow the replay order and give a retrieval route when shortened.

The first three JSON lines grade five tasks at 8, 128 and 2,048 records. Success requires the expected answer and evidence, including an empty result for Elm. One miss among 15 cases falls below 95%. Scores, hits and duplicates count one stable round. Duplicate snippets ignore case, outer whitespace and highlight marks within a query. The duplicate rate must stay below 5% in each group.

The fourth line checks stress cases separately after adding 27 records. Common requires 20 distinct full hits from 24 long candidates in the replay. Escaping requires the full quoted, escaped Unicode record in the replay and a matching excerpt in the preview. Twins requires both moments despite their shared title. Search omits IDs, so the scorer distinguishes the moments by timestamp and text.

Each group reports default and control distributions separately over five rounds, including per-query median and p95 milliseconds around the in-process server call. The input estimate counts the tool name and arguments. Output counts the entire returned text including JSON escapes. The maximum input plus output must fit 500 tokens on every default call. The byte cap bounds responses only. Long caller arguments can exceed the fixture budget. Session setup, transport and client prompts are excluded.
