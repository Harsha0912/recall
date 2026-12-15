# Show the newest error line in the context note

`get_current_context` now says what last went wrong on screen, so Claude does not have to call `get_recent_errors` to learn it.

## What we chose

- The note has one line, "Last error: HH:mm App: error text", right after the Now line and the pins block. It names the newest error seen in the note's 30-minute window.
- Errors are found with `ErrorLineDetector.errors(in:title:)`, the same detector `get_recent_errors` uses, walked the same way: moments newest first, and the first error in the newest moment that has one. There is no second detector.
- The moments the note already loads are read with `withText: false`, so they have no screen text and cannot show an error. The note makes one more query, `moments(from:to:limit:newestFirst:)` over the 30-minute window, newest first, capped at 200 moments. An error older than the newest 200 moments in the window is not shown.
- That query goes through the same `MomentStore` as every other note query. In the Claude view that store carries the hidden-from-Claude filter in SQL, so errors from hidden apps and sites never reach the line. A test checks this with a hidden app that has a newer error.
- App and error text are each redacted with `MCPTools.outgoing` and then cut with `shortLabel`, the app to 60 bytes and the error to 100 bytes, as pins do. A card number or key is masked before the cut can split it into a piece the redactor no longer sees. The line stays under about 200 bytes.
- Trimming: when the note passes 1,300 bytes, the research evidence goes first, then the window and search lines, then the error line, and only then pins. The Now line and the other top lines are never trimmed. The error is worth more than a window list that `get_recent_activity` can show in full, and `get_recent_errors` can show it again. Pins rank above it because the person chose them by hand.

## What it costs

- One more bounded query with screen text each time the note is built.
- The line can repeat an error that is still on screen in the Now window. We keep it, because the Now line has no screen text.

## Where to look

- `Sources/RecallServer/RecallQueries+Current.swift`
- `Sources/RecallServer/RecallQueries+Errors.swift`
- `Tests/RecallServerTests/ErrorContextTests.swift`
