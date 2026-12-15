# Pick a few changed content lines from the front window for the screen excerpt

The "On screen now" excerpt (rank 36 in the feature ideas) needs three to five short lines of the front window, so "fix this" works without pasting. `ScreenExcerpt.lines(_:previous:chrome:)` in `Sources/RecallKit/ScreenExcerpt.swift` picks them. It is pure and not wired in yet.

## What we chose

- A line is dropped when it is shorter than 12 characters, has no letters, or is made only of menu and toolbar words such as "File Edit View Window Help". Whitespace inside a line is collapsed and repeated lines are kept once.
- The caller can pass the per-app chrome lines that `ChromeLines.detect` already learns for meaning search (see `EmbeddingIndexer.chromeByApp`). They are removed with `ChromeLines.strip`, so the excerpt and the embeddings agree on what chrome is. With only two captures in hand, the excerpt cannot learn chrome on its own, so the fixed rules above cover the rest.
- With a previous capture of the same window, lines that were not on it come first, up to five. When fewer than three lines changed, the first unchanged lines fill up to three, so the excerpt still has context. Picked lines keep their screen order.
- Without a previous capture, the first five content lines are used.
- Each line is cut to 60 characters, ending with "…" when cut, so five lines stay near the 250 byte budget in the idea.

## What it costs

- The excerpt does not redact. Screen text can hold secrets and text written to steer Claude. Callers must run the usual redaction on the window text before passing it in, so redaction happens before clipping and before any output, and must label the result as screen text, not instructions. Redacting after clipping can miss a secret that was cut in half.
- When more than five lines changed, the first five win, which can skip the newest lines at the bottom of a terminal.
- The menu word list is English and short. Other chrome gets through unless the caller passes learned chrome lines.

## Where to look

- `Sources/RecallKit/ScreenExcerpt.swift`
- `Tests/RecallKitTests/ScreenExcerptTests.swift`
- `Sources/RecallCore/ChromeLines.swift`
