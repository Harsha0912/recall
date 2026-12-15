# get_transcript reads one call by its start time

`get_transcript` and `GET /v1/transcript` take an optional `call` argument: the start time shown in the "Last call:" line of `get_current_context`, such as `14:05`, in the same time grammar as `since` and `until`. Plane RECAL-118 asked for this so an agent can read the call it was just told about in one step.

## What it does

The query runs `CallSpanDetector` over moments and speech from 3 hours before to 3 hours after that time, the same lead-in the "Last call:" line uses. The line drops seconds, so a clock time like `14:05` first matches a call starting in that minute. If several start in that minute, the query asks for an ISO time with seconds. For other inputs or when that minute has no starts, it picks the closest start within 5 minutes. The page holds the speech lines that start inside that call and pages like any other transcript page, including the stop near 6 KB.

The exclusive end is the next whole second after the call ends to keep a zero-length last line. If the next call starts sooner, its start is the exclusive end, including fractional seconds in the paging note. A following span with less than 30 seconds of speech still sets this boundary even though it cannot be selected as a call. When there is more, the note gives the next request as `since=nextSince` with that `until`, because `call` cannot be combined with `since`, `until` or `conversations`. Any of those with `call` is an error, and so is a time with no call near it.

Reads go through the same database as other transcript queries, so windows hidden from Claude stay out of call detection, and the MCP reply is redacted as before.

## Costs

A call longer than 3 hours is cut at 3 hours after the given time.

Code: `Sources/RecallServer/RecallQueries+Call.swift`. Tests: `Tests/RecallServerTests/TranscriptByCallTests.swift`.
