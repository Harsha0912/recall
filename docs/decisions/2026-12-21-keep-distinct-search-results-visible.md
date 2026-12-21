# Keep changed wording and separate visits visible in search

This revises “2026-12-12: Search drops near-duplicate screen results” in `DECISIONS.md`.
Two decisions can use the same words in opposite order. One changed word in a long
document can also leave its SimHash almost unchanged. Search used to hide the second
result in both cases, even when each decision was searchable on its own.

`Diversify.swift` normalizes the text and uses its hash to find possible repeats.
It checks the actual text and stored address before grouping. The lookup table
holds hashes and row positions, so it does not keep a second copy of each
document. Case, spacing, ordinary trailing punctuation and periods between
letters can differ. Signs, comparison operators, numeric separators and other
symbols still matter.

Nearby copies without a web address still group across apps. A repeat must
fall within ten minutes of the first ranked capture or its recorded duration.
This uses the existing idle threshold in `SessionSplitter.swift`. Comparing the
two captures directly keeps a lower-ranked, unrelated result from joining two
visits when a reader loads more rows.

This grouping runs after rank fusion and before the result limit for all search
clients. Changed boilerplate may now take another row. The tradeoff keeps a
changed name, decision or return visit available to inspect. The native panel
keeps its existing grouping for recent activity and repeated speech.

`PanelSearch.swift` uses the grouped screen IDs to keep the original row in place
when a deeper search picks a different capture. It adds only newly counted
repeats. `SearchPanelRow.swift` shows the recorded web host when available and
the match source beside the time. The visible row and its accessibility label
use the same completed request. Long titles have less space.

See `SearchRecognitionTests.swift`, `PanelPagingTests.swift`,
`SearchAdjacencyTests.swift` and `DiversifyTests.swift` for the controls.
