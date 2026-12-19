# Held screen text survives a busy save

## Problem

The app holds growing screen text in memory for up to 30 seconds (`shortestUpdateGap`) before it updates the saved moment. When that update failed with SQLITE_BUSY, `CapturePipeline.persist` forgot the held text. On a window switch the text could be lost even when the next tick could have saved it. SQLITE_BUSY can occur when another connection holds the write lock past the 5-second busy timeout, such as `recall capture`, a long delete, or another write. A stale database snapshot can also cause an immediate busy error.

## Decision

When an update to an existing held moment encounters SQLITE_BUSY or SQLITE_LOCKED, `persist` keeps the held text and the merge state, then rethrows. The tick still reports the failure. The next capture or `finishHeld` tries the same update again. A failed first insert or any other error still resets the merge. The OCR cache leaves an excluded or empty window before the flush, even if the flush must be retried.

## Tradeoffs

- Nothing new is captured. The change only saves text that was already captured and would have been saved without the busy error.
- A delete request still drops held text through `forgetLastSaved`, so the retry cannot bring back deleted text.
- `ScreenTextSource.stop` still resets the merge after one try, so a busy error at the moment of stopping still loses held text.

`Tests/RecallKitTests/HeldTextBusyFlushTests.swift` holds another writer's lock during the window switch, then reopens the database and checks that the held text was saved exactly once.
