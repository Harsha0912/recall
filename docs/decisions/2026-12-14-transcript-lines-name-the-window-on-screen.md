# Transcript lines give overlapping screen context

`get_transcript` and `GET /v1/transcript` can return `app` and `windowTitle` alongside speech. These fields describe a recorded screen observation. The speaker may have been talking about something else.

## How a line gets a label

`RecallQueries.withWindows` asks the caller's existing moment store for observations without screen text. Its sharing filter removes hidden apps and sites before matching. A moment qualifies when it starts before the speech segment ends and was last seen at or after the segment starts. This includes a single snapshot taken during speech. An earlier window never fills a gap.

If the qualifying observations disagree on the app or title, or none supply a label, the window is unknown. Speech remains available without a window label.

## Reading a page

The first known label on a page appears in full. A later line with matching evidence for the same label uses `sameWindow: true`. A line without a label or that flag resets the context. The next known label appears in full again. Labels count toward the page budget.
