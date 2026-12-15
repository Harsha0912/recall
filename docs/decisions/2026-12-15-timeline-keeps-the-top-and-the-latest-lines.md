# Keep the top and the latest lines of long screen text in the timeline

Rank 39 in the feature ideas. `get_timeline` and `/v1/timeline` used to send the first 2,000 characters of a moment's text. Scroll merge in `MomentMerge.extend` adds newly seen lines at the end of a moment, so for a long article the timeline showed the menus and the first screen, and never what was read further down.

## What we chose

- `TimelineText.clip` in RecallKit keeps text of 2,000 characters or fewer as it is. Longer text becomes the first 500 characters, a line that holds only `…`, and the last 1,497 characters, so the result is never longer than 2,000 characters.
- When a line break sits within 200 characters of a cut, the cut moves to it, so the head ends and the tail starts on whole lines. Otherwise the cut is exact.
- Lengths are counted in Swift `Character`s, so a cut never splits an emoji or another multi-scalar character.
- `RecordEntry.init(moment:)` calls it in place of `prefix(2_000)`. The page byte budget and the `truncated` flag stay the same.
- `/v1/context`, which the search page reads, passes `headAndTail: false` and still gets the first 2,000 characters, unmasked, so the search page and its "cut to the first 2,000 characters" note are unchanged.

## Masking runs before the cut

Screen text is masked when it is saved, and the MCP tools mask every string again before it leaves (`MCPTools.masked`). That second pass ran after the cut. A card number that crosses a cut would reach it in two pieces, and neither piece looks like a card, so "4111 1111" could leave unmasked. This was already possible at the old 2,000-character cut, and the new middle cut adds a second place.

So when a moment's text is long enough to be cut, `RecordEntry.init(moment:)` first runs it through `MCPTools.outgoing`, the same masking the MCP output uses, and only then clips it. Short text is not cut and is masked on the way out as before.

## What it costs

- Long moments are masked twice on the MCP path: once in full before the cut, once on the clipped text. Only moments over 2,000 characters pay this.
- `/v1/timeline` now also gets masked text for long moments, which it did not before. It is the same masking the MCP tools apply. The search page does not read `/v1/timeline`.
- `ChromeLines` are not stripped yet. A long page may still spend part of the head on menus.

## Where to look

- `Sources/RecallKit/TimelineText.swift`
- `Sources/RecallServer/RecordEntry.swift`
- `Sources/RecallServer/RecallQueries+Context.swift`
- `Tests/RecallKitTests/TimelineTextTests.swift`
- `Tests/RecallServerTests/TimelineClipMaskTests.swift`
