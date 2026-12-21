# A pause discards a video save that was put off

When the disk runs low, Recall finishes the open movie and saves it. If you pause during that save, Recall throws the movie away. Before this change it only undid a save that had reached the database. If the database stayed busy past every retry, `SegmentSaver` kept the movie and a pending row for later, and the next media sweep brought the discarded frames back.

`SegmentSaver` now tells the recorder which movie it put off. If a pause or a delete arrived during the save, `FrameRecorder+Evidence` removes the pending row first and then the movie, before looking at the database. Neither step needs the database, so a lock that outlasts the pause cannot stop them.

A sweep can recover the row in the moment before the recorder removes it. The recorder therefore also deletes any database row for that movie. If the database is still busy, it reads instead. A sweep that starts later finds no pending row and cannot bring the video back. A sweep in another process that already holds an open transaction for that whole wait could still add a row after the read. The movie file is gone by then, so that row has no picture. If the row is there, or a file cannot be removed, the status says that a video could not be removed.

The cost is one more wait for the database, up to five seconds, when you pause during a busy save.

One short gap remains. If the app dies after the pending row is written and before the recorder removes it, the next launch recovers the video. A crash earlier in the save leaves no pending row, and the sweep removes the movie.

The rule for what a pause discards has not changed. A movie that finished before an ordinary pause is kept, including one whose save was put off. So is a movie whose save had already ended, saved or put off, before the pause. Older pending rows are not touched.

`PauseBusySaveTests.swift` covers both capture modes, a save with no pause, an ordinary pause, a delete, a sweep that gets there first and a file that cannot be removed.
