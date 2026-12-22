# Share a video frame only right after its app was read

This refines `2026-12-15-hide-frames-from-claude-by-their-moment.md` for `/v1/frames` and `/v1/frame`. When an app or site is hidden from AI apps, a request with the full server token gets a frame only if Recall read the text of an app that isn't hidden just before the frame was taken.

## The rule

A frame has no app of its own, so its app has to be proved by the text reads around it. A linked frame is shared only when all of these are true:

- The newest record that started before the frame is shown, and the frame was taken up to 2 seconds after that record's first or last read.
- No hidden record was on screen within 2 seconds of the frame.
- The next record, if it starts within 10 minutes, is shown.

Each record is checked against the rules at its own time and at the frame's time. If any of these fails, the list leaves the frame out, `/v1/frame?id=` answers 404 and `/v1/frame?at=` looks for the nearest frame that passes. A timed rule asks for this proof only within 2 seconds of its protected time. With no hide rules nothing changes, and the search page and Recall's own windows show every frame.

The MCP image tool has its own checks, which ask for a saved list of the apps on screen.

`VideoStore.showingOnlyProvenApps()` in `Sources/RecallStorage/MomentStore+Hidden.swift` adds the rule to the query, and `Sources/RecallServer/RecallQueries+Frames.swift` uses it. It works on recordings that already exist. The database, the file formats and saved history do not change.

Tests: `frameSharingFollowsTheReadsAroundIt` in `Tests/RecallStorageTests/HiddenMomentTests.swift` and `Tests/RecallServerTests/SharedFrameTests.swift`.

## What this costs

- While a hide rule is set, AI apps using these two routes get far fewer frames, because many frames of allowed apps have no read just before them.
- The proof is as fine as the reads, which are 2 seconds apart by default, and it covers the app in front.
- A listing over a long history takes longer when most of its frames are left out.
