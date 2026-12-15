# get_open_threads suggests candidates on request

RECAL-76 asked for an hourly "threads to pick up" wrap so Claude can act on what was said. We added a read-only MCP tool, `get_open_threads`, instead of a job that runs every hour. It looks back 1 hour by default, up to 4 hours with `since`, and answers in at most 5 lines and 1,000 bytes, newest first.

## What it lists

- Spoken sentences that sound like a promise or an open question. A sentence counts when it has at least 4 words and contains one of "I'll", "I will", "let me", "we should", "can you", "send", "follow up" or "next step" as whole words, or ends with "?". Small talk such as "can you hear me" or "how are you" never counts, and a question that ends in a tag like "right?" or "you know?" counts only if it also has one of the promise words.
- Errors with no web search or minute on one page found within 10 minutes of the first sighting in the requested range. The check uses available records. Page visits stop at the end of the range, while searches can extend 10 minutes beyond it.

The agent decides what still needs attention. Each speech line shows the time and the speaker label with its stream, such as `Speaker 2 (system)`, never "you". The header tells Claude that labels are not names and to check `get_transcript` before saying who promised what.

## Why

- No new timer, no new file and no new column. The list is worked out from the transcript and screen rows each time Claude calls the tool, so deleting the audio or text removes it too.
- Rules instead of a model, like `DayRecap`, so the answer is cheap and the same each time.
- Recall redacts speech before splitting it into sentences and redacts error lines before formatting them. The whole answer then goes through `MCPTools.outgoing` like every other tool.

## Cost

- Word lists are English only, and they miss promises without those words ("I'll do it" is too short) and catch some idle remarks with them.
- If the same sentence was said twice in the range, only the newest is shown, whoever said it.
- The "windows left mid-task" part of the design note is not here: `get_current_context` already lists the last work sessions.

Read `Sources/RecallServer/OpenThreadFinder.swift`, `Sources/RecallServer/RecallQueries+OpenThreads.swift` and `Tests/RecallServerTests/OpenThreadFinderTests.swift`.
