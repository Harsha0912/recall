# get_transcript reads one call by its start time

`get_transcript` and `GET /v1/transcript` take an optional `call` argument: the start time shown in the "Last call:" line of `get_current_context`, such as `14:05`, in the same time grammar as `since` and `until`. Plane RECAL-118 asked for this so an agent can read the call it was just told about in one step.

## What it does

The query runs `CallSpanDetector` over moments and speech from 3 hours before to 3 hours after that time, the same lead-in the "Last call:" line uses. It picks the call whose start is closest to the given time, within 5 minutes, because the line shows minutes and drops seconds. The page holds the speech lines that start inside that call and pages like any other transcript page, including the stop near 6 KB.

The page ends one whole second after the call ends, so a zero-length last line is kept and the time reads exactly in ISO form. When there is more, the note gives the next request as `since=nextSince` with that `until`, because `call` cannot be combined with `since`, `until` or `conversations`. Any of those with `call` is an error, and so is a time with no call near it.

Reads go through the same database as other transcript queries, so windows hidden from Claude stay out of call detection, and the MCP reply is redacted as before.

## Costs

A call longer than 3 hours is cut at 3 hours after the given time. Speech from a call starting less than a second after this one ends could appear on its last page.

Code: `Sources/RecallServer/RecallQueries+Call.swift`. Tests: `Tests/RecallServerTests/TranscriptByCallTests.swift`.
