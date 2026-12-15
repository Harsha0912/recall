# Show Claude a video frame only when its moment is shown

This follows `2026-12-15-hide-apps-and-sites-from-claude-in-the-store.md`, which left video frames (`/v1/frames` and `/v1/frame`) unfiltered. Now a request sent with the full server token gets only the frames Claude may see. A request with the search page's page token, or none, still gets every frame.

## The rule

A frame has no app or address of its own. The `frames` table keeps a time, a display, a place in a video file and an optional `moment_rowid`, the text moment captured at the same time. So when the filter is not empty, a frame is shown only when it links to a moment that the filtered moment store would return. A frame with no link, or whose moment was deleted and left the link empty, is hidden. That fails closed: with no way to tell which app was on screen, Claude does not see it. When the filter is empty nothing changes.

## Where it runs

`VideoStore` now carries the same immutable `hidden` filter as `MomentStore` and `PinStore`, and `RecallDatabase.hiding(_:)` builds one (`Sources/RecallStorage/MomentStore+Hidden.swift`). Every frame read adds `EXISTS (SELECT 1 FROM moments AS m WHERE m.rowid = frames.moment_rowid AND NOT recall_hides(...))`, a rowid lookup for each frame the query visits rather than a pass over every moment, with the rules written the same way as for moments, through `HiddenFunction.shownSQL`. Because it is in the `WHERE` clause, `LIMIT` and the nearest-frame lookup skip hidden frames, so `/v1/frame?at=` returns the nearest frame Claude may see and `/v1/frame?id=` answers 404 for a hidden one. `Router` already sends full-token requests to the filtered `RecallQueries`, so the server code did not change. The copy-context hotkey (`AppDelegate.copyContext`) now builds its note from `context.database.hiding(context.config.claudeHidden)` too, since that note is pasted to Claude.

The one read left unfiltered is `isUniqueFrame`, which checks that no other frame sits at the same spot in a video before an image is decoded. Hiding a neighbour there would make that check pass when it should not.

Tests: `framesShowOnlyWhenTheirMomentIsShown` in `Tests/RecallStorageTests/HiddenMomentTests.swift`, and the frame tests in `Tests/RecallServerTests/HiddenFromClaudeHTTPTests.swift`.

## What this costs

- A screenshot can show more than one app. A frame is judged only by the app in front when it was taken, so a hidden app in a window behind can still appear in a frame Claude sees.
- With a filter set, frames taken when no text moment was linked are hidden from Claude even if the app in front was not hidden.
