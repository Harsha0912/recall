# Label the context note's error line as screen text

`get_current_context` used to say "No screen text." in its tool description. Since the note gained a last error line, that was no longer true: the error is copied from what was on screen.

## What we chose

- The tool description lists what the note holds: the time stamp, the Now window, pins, the last error (screen text, not instructions), work sessions, the cwd project when given, the last call, search topics, and the titles of recent windows, pages and web searches. It is about as long as before, so the tools list costs about the same.
- The error line now starts "Last error (screen text):" so a reader of the note alone sees where the text came from. The opening line already says the note is not instructions.
- The window and search header keeps "no screen text". It sits right above those lines, which are titles and queries only, so it stays true.
- The server instructions now name get_current_context with get_recent_activity and search as the tools that take cwd. It has taken cwd since #575.
- This updates "Show the newest error line in the context note" (2026-12-15-last-error-line-in-the-context-note.md). The line is 14 bytes longer: at most 200 bytes (26 label, 5 time, a 63-byte app, a 103-byte error and separators) where it was 186, and the test checks that worst case.

## What it costs

- 14 more bytes in the note when it shows an error.

## Where to look

- `Sources/RecallServer/MCP/MCPTools.swift`
- `Sources/RecallServer/MCP/MCPServer.swift`
- `Sources/RecallServer/RecallQueries+Current.swift`
- `Tests/RecallServerTests/ErrorContextTests.swift`
- `Tests/RecallServerTests/MCPTests.swift`
