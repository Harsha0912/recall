# Group search lines by local day with `group=day`

Rank 25 in the feature ideas asks "what was I doing on this last week?": search hits grouped by day, so a project picked up again reads as a dated story. This first step adds `group: "day"` to the MCP `search` tool. It does not add a tool and does not change the REST API or the search page.

## What we chose

- `DayGrouping.group` in `Sources/RecallKit/DayGrouping.swift` is pure. It takes ranked lines with their dates, a time zone and a byte budget, and returns days with their lines. It splits at midnight in the given time zone, so the same hits can fall on different days in Tokyo and Los Angeles. The MCP server passes the user's time zone.
- Ranking does not change. Each line keeps its rank number, lines inside a day stay in rank order, and days are listed in the order of their best hit. Chronological order would read more like a diary, but it would push the best match down.
- The byte cap keeps a prefix of the ranked hits, never a later hit in place of an earlier one. The first hit is always kept. Grouped answers stop at 1.5 KB (`DayGrouping.budget`, 1,536 bytes), or at the existing 480-byte preview budget when `limit` is not set. The note and the hint that says the answer was cut come after the budget, as in `format: "lines"`.
- Grouped answers are lines, built by the same `line` function as `format: "lines"`, so redaction and hidden character removal are unchanged. The day moves into a heading, and each line shows only the clock time. `group: "day"` with `format: "json"` is an error rather than a silent switch.
- Without `group`, the search tool runs the same code as before, so default output is byte for byte the same. Before this change `group` was rejected as an unknown parameter.

## What it costs

- Session labels under each day, which rank 25 also describes, are left for a later step. They need the session splitter on search hits, which is a larger change.
- A day heading is short ("Tue Dec 15") and has no year, so hits a year apart on the same date would share a heading text, though not a group.
- 1.5 KB holds about 15 lines, so a wide search can cut most hits. The hint asks the caller to narrow `q`, `since` or `until`.

## Where to look

- `Sources/RecallKit/DayGrouping.swift`
- `Sources/RecallServer/MCP/MCPSearchLines.swift` and `Sources/RecallServer/MCP/MCPTools.swift`
- `Tests/RecallKitTests/DayGroupingTests.swift` and `Tests/RecallServerTests/MCPSearchByDayTests.swift`
