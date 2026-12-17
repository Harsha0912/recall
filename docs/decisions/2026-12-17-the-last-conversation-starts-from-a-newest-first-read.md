# The last conversation's start is found by reading newest speech first

`get_transcript` with `conversations=1` now finds the start of the last conversation by reading speech newest first. The answer is the same as before. This adds to [get_transcript can start at the last conversation](2026-12-15-get-transcript-can-start-at-the-last-conversation.md), which describes an oldest-first walk for every count. That walk still serves every count other than 1.

## Why

The oldest-first walk reads every speech row before `until`, and each row costs a table read because the text check needs the row. The cost grows with the whole speech history, not with the conversation asked for. `conversations=1` is the call the tool description suggests, so it is the common one.

## How it works

`NewestSpeech` in `Sources/RecallStorage/TranscriptStore+Groups.swift` starts at the newest speech row before `until` and steps back. A row that ends less than 300 seconds before the current candidate start joins the same conversation, and its start becomes the candidate. When the next older row leaves a gap, one more query looks for any older row with text that still ends less than 300 seconds before the candidate, such as a long stretch of system audio. If it finds one, the walk continues from that row. If it finds none, the candidate is the start.

That last query tests the end time on the `(started_at, ended_at)` index and reads a table row only for entries that pass, so proving the boundary reads the index and not the speech table. The row cursor stays open while the query runs, so both read the same database snapshot.

## What it costs

- Finding the boundary still reads the time index for all older speech once. There is no new column, table or index.
- Counts above 1 keep the oldest-first walk. A newest-first walk would repeat the index read for each conversation and get slower as the count grows.
- The file now holds two ways to find a conversation start.

## Tests

`aConversationStartMatchesAnOldestFirstWalk` in `Tests/RecallServerTests/ConversationTests.swift` compares both paths with a plain oldest-first walk over made-up speech: tied starts, rows that end before they start, long rows, rows without text, and gaps of exactly 300 seconds and just under. The existing conversation tests still cover the split at 300 seconds and a long segment that bridges newer rows.
