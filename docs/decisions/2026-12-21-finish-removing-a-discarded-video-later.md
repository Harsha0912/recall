# Finish removing a discarded video after the database frees up

This builds on [A pause discards a video save that was put off](2026-12-21-a-pause-discards-a-deferred-save.md).

A video save can reach the database just before a pause discards it. Undoing that save deleted the database row first and the movie second. If the database stayed busy for the whole five-second wait, the delete failed and both stayed. The status said so, but nothing tried again.

`DiscardedVideo` now removes the video in this order:

1. Write an empty marker in the `discarded-video` folder, named after the video's date and ID.
2. Remove the pending row, the movie, the local-only movie and its coverage page.
3. Delete the database row.
4. Remove the marker.

Only step 3 needs the database. If it fails, the movie is already gone and the marker stays. While a marker is there, `VideoStore` leaves that video and its frames out of every read that returns them, so search, playback and sharing cannot see it.

The recorder tries again every 10 seconds while it runs. Each media sweep also tries, including the one at the next start. One attempt covers every marker in a single transaction, so it waits for the database once. The status says a discarded video is still being removed until the marker is gone, and the app keeps that line current while paused. If Recall cannot read the marker folder, it returns no saved video, says so in the status and keeps trying. A save that was put off uses the same steps, so a sweep in another process cannot bring its row back after the pause.

We chose marker files over a new table because a busy database is the reason the removal cannot finish. The database layout does not change. Each video read costs one extra folder listing.

If the marker cannot be written, the movie and row are still removed when possible. If the row then fails, the status reports it and nothing tries again. The menu no longer says recording is limited in that case, because recording itself still works. An app that dies between saving a video and writing its marker keeps that video. An older version of Recall ignores the markers, so it can list a row whose movie is gone.

`PauseUndoBusyTests.swift` covers adaptive, steady and local-only video, a restart, a removal cut short part way, two removals at once, an unreadable folder, a pending row left behind, a marker that cannot be written and unrelated files in the folder.
