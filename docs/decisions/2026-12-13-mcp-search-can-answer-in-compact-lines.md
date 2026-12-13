# MCP search can answer in compact lines

The MCP `search` tool takes an optional `format` argument. `json`, the default, gives exactly the answer it gave before. `lines` gives one plain-text line per match, in the same order (times here in UTC):

```text
1. Fri Jan 15 08:00 screen Safari | Flight confirmation - United (example.com): Your trip is confirmed. ...
Preview. Set limit=20 for full results.
```

Each line has the match's rank, its day and time in the user's time zone, `screen` or `audio`, the app or speaker, the window title, the web host and the snippet. A note from the search, such as "meaning search is off", follows the matches, and "No results." stands in for an empty answer. Plane RECAL-38 asked for this so Claude can get the same matches for fewer bytes. Harsha agreed to it as an opt-in, so JSON stays the default.

## What stays the same

- The search itself. `MCPTools.call` takes `format` out of the arguments before `RecallQueries.search` runs, so the query, ranking, limit and answer lines are the same in both formats. The REST API never sees `format`.
- Redaction. Every field goes through `MCPTools.outgoing`, the same function the JSON answer uses through `MCPTools.masked`. The host comes from the URL before redaction and is then redacted on its own, because a redacted URL such as `?token=[REDACTED:...]` may not parse.
- The preview. Without `limit`, JSON keeps the matches that fit in 480 bytes. `lines` keeps whole lines that fit in the same 480 bytes, at least one, and ends with the same hint when it left any out. It never cuts a snippet, so the first line alone can run past 480 bytes.

## Reused, not new

Times use `RecallQueries.dayFormatter` and `DayRecap.clockFormatter`, the formatters behind `get_current_context`. `dayFormatter` was private and is now internal. App, speaker, title and host go through `DayRecap.oneLine`, which also caps them at 80 characters, as in the context note. The snippet is not capped: `MCPSearchLines.flat` only turns control characters and line breaks into single spaces.

## Matches have no ID

`SearchResult` carries no ID in the JSON answer, so a line starts with its rank. Adding an ID would change the default JSON, which this change must not do.

## How it is measured

`MeaningSearchSamples` (the 40 passages and 20 questions of the live meaning tests) moved from `RecallKitTests` to `RecallTestSupport`, so server tests can use them. `linesListTheSameMatchesInTheSameOrderAsJSON` in `Tests/RecallServerTests/MCPSearchLinesTests.swift` indexes the passages with `HashingEmbeddingEngine`, asks all 20 questions in hybrid mode in both formats, without `limit` and with 5 and 20, and checks that each line has the rank, time and kind of the JSON match at the same place. It prints one `MCP_LINES_BYTES` line per limit with JSON bytes and lines bytes. The token figures on that line are an estimate, bytes divided by 4, the same rule as `ClaudeStatus.tokens`; they are not tokenizer counts. The hashing engine is not the real model, so these numbers show the size of the two formats, not real search quality. Numbers for a real history need a run on the test Air.
