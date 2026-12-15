# Coalesce updates to a growing moment for 30 seconds

A streaming reply can change on every screen read. Rewriting a moment also rewrites its search index entry. The app can skip intermediate database writes while the same window keeps adding text. The CLI still writes immediately because Control-C can end its capture loop without a shutdown callback.

## How updates work

The app sets `shortestUpdateGap` to 30 seconds. Capture still applies exclusions, redacts text and merges each change. The pipeline compares the next screen with the latest observed snapshot, including a change still waiting for a write. It keeps the last persisted moment to check against the database at write time.

On the first capture at or after the deadline, a steady screen saves the pending update with its original observation time. A change that starts a new moment saves the previous update first. Scrolling can incorporate the pending change into an immediate write.

## Boundaries

Pause, lock, lost access, an excluded window and normal shutdown finish only previously allowed updates. A request to discard buffers drops the update without writing. The write transaction checks that the stored moment still matches the original before updating it. A missing or replaced row cancels the write. There is no fallback insert for that update. A failed write, a changed row or a source stop clears the merge state. Masks still apply to matching values in the same window when a label scrolls away. An explicit discard clears that state too.

## Tradeoffs

Search can lag until the next capture at the deadline. A crash can lose changes still in memory. This reduces writes during sustained growth. Redaction and merge work still run on each change, and CPU savings have not been measured.
