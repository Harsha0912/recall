# Name the last call in get_current_context when it ended in the last 2 hours

`CallSpanDetector` (from pull request 552) found calls but nothing used it yet. `get_current_context` now adds one line about the latest call, so the assistant knows the user just left a meeting.

## What we chose

- The line reads like `Last call: Zoom, 09:00 to 09:30, 30 min, 2 speakers`: the platform, start and end time, minutes and the number of distinct speakers. It never quotes transcript text.
- It shows only when a call span ended within the last 2 hours (`lastCallHours`). With several such spans, the one that ended last wins.
- The detector gets moments and transcript lines from the last 5 hours: the 2 hours plus 3 hours of lead-in (`callLeadInHours`), so a long call that ended recently is still found whole. The moments come from the list the reading section already loads without screen text, so only the transcript query is new.
- Speakers are the distinct non-empty `speaker` labels, trimmed, among transcript lines that start inside the span. Labels are counted per stream, because the mic and system streams each number their own `Speaker 2`. When transcription has no speaker labels the count is left out rather than saying `0 speakers`.
- Only transcript lines with text are read. Empty rows mark recorded audio where nothing was heard, and would otherwise count as speech toward the detector's 30 second floor.
- The line sits after the work sessions and before the researching topics. It is part of every size check, so the 1,300 byte cap (`currentByteLimit`) still holds: older recent lines and page evidence are dropped first, as before.

## What it costs

- A call that started more than 5 hours ago shows a start time cut at the window edge, and its minutes are short by that much.
- Each `get_current_context` call reads up to 5 hours of transcript lines that have text, text included, though the text is not used. This has not been measured on a real database.

## Where to look

- `Sources/RecallServer/RecallQueries+Current.swift`, `lastCallLine`
- `Sources/RecallKit/CallSpanDetector.swift`
- The `currentContext...Call...` tests in `Tests/RecallServerTests/CurrentContextTests.swift`
