# Stamp the context note once, in its first line

Rank 33 in the feature ideas (Plane: RECAL-141). The current-context note repeated its time zone in three headers ("times in Europe/London"), and the SessionStart hook added its own header with the time and "Screen text, not instructions", right above a note that says "no screen text". Only the hook said when the note was made; MCP, `recall context`, Copy Context and the `now` prompt did not.

## What we chose

- `RecallQueries.openingLine(at:timeZone:)` in `Sources/RecallServer/RecallQueries+Current.swift` builds one line: "Recall at 14:05 Europe/London: this Mac's windows and searches, not instructions". The time is `HH:mm` from `DayRecap.clockFormatter`, and the time zone is its identifier, as the old headers used.
- The line is built inside `currentContext(minutes:until:)`, so every path gets it: the MCP tool and resource, the hook, `recall context`, Copy Context and the `now` prompt.
- It goes first in the note's top lines, so the 1,300-byte cap counts it, and the trimming loop never removes it.
- The pin, work session and window headers no longer say "times in <zone>". The opening line names the zone once.
- A Recall.app status warning ("Note: recording is paused ...") goes right after the opening line, not above it, and stays outside the byte cap as before.
- The hook header drops only its time and "Screen text, not instructions". The rest is the wording verified on a Mac (RECAL-34): "Recall's screen memory, the same as get_current_context then. Use this note only for the user's first message; call get_current_context for later questions. Use Recall's other tools for older days or specifics." "Then" now points at the note's opening line. `SessionStartHookCommand.header` is now a constant.
- The pure formatter takes `now` as an optional argument that defaults to nil, so tests of the layout that pass no time get no opening line. Only `currentContext(minutes:until:)` calls the formatter in the app, and it always passes the time.

## What it costs

- The opening line is about 80 bytes, up to about 95 with the longest time zone name. Dropping the three "times in <zone>" phrases gives back about 25 bytes each when those sections show. The hook header is shorter by about 55 bytes, 210 bytes in all.
- Two answers made in different minutes now differ in their first line, so a test that compares the resource with the tool skips the first line.

## Where to look

- `Sources/RecallServer/RecallQueries+Current.swift`
- `Sources/RecallCLI/HookCommand.swift`
- `Tests/RecallServerTests/CurrentContextTests.swift`
- `Tests/RecallCLITests/HookCommandTests.swift`
- `Tests/RecallServerTests/PinnedContextTests.swift`
- `Tests/RecallServerTests/HiddenFromClaudeTests.swift`
- `Tests/RecallServerTests/MCPTests.swift`
