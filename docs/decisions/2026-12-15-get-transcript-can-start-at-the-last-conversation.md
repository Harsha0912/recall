# get_transcript can start at the last conversation

`get_transcript` and `GET /v1/transcript` take an optional `conversations` argument, a whole number of 1 or more. With `conversations=1` the page starts at the first speech of the last conversation before `until` (now by default). With `conversations=2` it starts one conversation earlier, and so on. A gap of at least five minutes separates speech groups for retrieval only. A group does not establish that a call or conversation occurred. Plane RECAL-81 asked for this: on the test Mac, "What was said in the last conversation?" took 21 `get_transcript` calls, 122 KB and 54 s, and still answered with 76 minutes of talk.

## Why this shape

- It is one more argument on a tool Claude already calls for speech, so it costs one short field in the tool list and no new tool. The tool description now suggests `conversations=1` instead of `since=15m`.
- The answer is the same page as before. Paging still works with `since=nextSince`, because every segment from the start of the last conversation up to `until` belongs to that conversation.
- Boundaries are worked out when the tool runs, from the start and end times of the stored segments. There is no new column, table or index, so nothing changes in the schema or in recording.
- `conversations` replaces `since`. Asking for both is an error, so it is always clear where the page starts.

We did not add a list of conversations to the first page. It would add bytes to every transcript answer, including the pages that do not need it, and it would change what REST clients read.

## How the split works

`SpeechGroups` in `Sources/RecallStorage/TranscriptStore+Groups.swift` walks the segments oldest first and keeps the latest end time seen so far. A segment that starts 300 seconds or more after that end time starts a new conversation. Keeping the latest end means a long segment, such as a stretch of system audio, holds the conversation together even when a shorter segment ends earlier. Segments with no text do not count as speech. The speaker filter does not move the boundaries: `speaker=me` with `conversations=1` gives what you said in the last conversation, split by everyone's speech.

`TranscriptStore.speechGroupStart` streams only timestamps in index order before `until`. An older, long segment can bridge a gap in any fixed-size batch of newer rows. For the latest group, one cursor keeps the last start. For the Nth latest group, a second cursor trails the first by N minus one groups. If fewer than N groups exist, it stays at the first group. Both cursors share the same database read snapshot.

## What it costs

- 5 minutes is a guess. Two calls with less than 5 minutes between them read as one conversation, and a meeting with a 5 minute silence reads as two. Speech from system audio, such as a video, counts like any other speech and can join two conversations.
- Finding the boundary scans the speech history up to twice. Memory stays constant even for large counts. The transcript itself still pages at about 6 KB.

## Tests

`Tests/RecallServerTests/ConversationTests.swift` checks the split at exactly 300 seconds and at 299.9 seconds, a long segment holding a conversation together, `conversations` of 1, 2 and more than there are, an `until` before any speech, the default `until`, a conversation longer than one read of 500 segments, and the errors for `since` with `conversations` and for 0.
