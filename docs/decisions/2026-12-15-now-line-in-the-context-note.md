# Start the context note with a Now line for the window in front

Rank 29 in the feature ideas asks for a "Now: App: Title (host)" line in the current-context note, so Claude sees what is in front before anything else.

## What we chose

- `RecallQueries.nowLine(_:since:)` in `Sources/RecallServer/RecallQueries+Current.swift` builds the line from the newest of the moments the note already loads for reading pages and time on screen. It adds no query.
- Those moments come from the Claude-facing database, which leaves out Claude-hidden apps and sites in its SQL. So when a hidden app is in front, the line names the newest shown window instead.
- The line has no host when the moment has no URL, and no line at all when the newest moment ended before the note's window (30 minutes by default), so an old window is never called "now".
- A search results page in front still gets a Now line, though the window list below leaves it out. The Now line says what is on screen; the list leaves results pages out because it reports searches as searches, not as pages.
- The line goes first, above work sessions, the last call and research topics. The note's byte cap counts it, and the trimming loop never removes it, as with the other lines at the top. App, title and host each go through `DayRecap.oneLine`, which caps them at 80 characters.
- The whole note still goes through `MCPTools.outgoing` (and `OutgoingText.shown` for `recall context`), so the line is redacted like the rest.
- The newest error line from the same idea waits for rank 26.

## What it costs

- The Now line often repeats the first window line below the header. We kept both, because the window line carries the time and minutes on screen.
- Titles are not cut shorter than 80 characters, so in a note with long work session names and a long Now line, the top lines alone could still pass 1,300 bytes, as they already could before.

## December 16 update for the assistant note

Two windows can share the first 80 characters and differ only in a final word such as “Approved” or “Rejected”. The assistant note allows complete titles up to 120 UTF-8 bytes so that two such titles take at most 240 bytes of the 599-byte note. Longer titles keep the existing 80-scalar rule, including titles with many multibyte characters.

If the equal split would clip the current line, the compact formatter checks whether the masked lines fit together. It counts the header, line breaks and omission notice. This keeps the last word when shorter lines leave enough room. When the current line already fits, the compact note keeps its usual length. The terminal note and daily recap retain their existing limits.

## Where to look

- `Sources/RecallServer/RecallQueries+Current.swift`
- `Tests/RecallServerTests/CurrentContextTests.swift`
- `Tests/RecallServerTests/HiddenFromClaudeTests.swift`
- `Tests/RecallServerTests/OutgoingRedactionTests.swift`
