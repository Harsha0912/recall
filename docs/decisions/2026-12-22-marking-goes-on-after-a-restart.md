# Marking goes on after a restart

Every update restarts Recall, and that used to end an open mark without saying so. Now a mark that is
on when Recall quits, updates or crashes is on again after the next start, from the same start time.

- **What is kept:** one date in the app's own settings, `contextRangeMarkingSince`, only while a mark is
  open. Test copies, and copies with another data folder, keep and log nothing.
  Recall compares the folders, because the local updater names the normal one when it restarts Recall.
- **When it comes back:** once the marker is available, so after recording is on and the session is
  confirmed. Until then Settings says the mark is waiting, and Cancel drops it. It never resumes a
  paused Recall.
- **When it doesn't:** if it began more than 12 hours ago or in the future, or if recordings were
  deleted after it began. Settings > Shortcuts says which. Recall keeps checking while a mark waits, so
  it can't wait for days in a paused Recall.
- **What ends an open mark:** stopping, cancelling, pause, lock, sleep and any delete, as before. Pause,
  lock and sleep don't end a mark that is still waiting after a start.
- **Own windows:** "While Marking" follows the marker, so it records them again from that moment, not
  from the old start.

A `recall delete` while Recall is closed used to leave no trace. It now saves its time in the existing
`discardBuffersRequestedAt` field of `control.json`. If that file can't be read, the time isn't saved,
and the mark can come back once the file is repaired. A new install without a welcome record counts as
deleted too.

The app's log says `marking on` or `marking off` each time, with nothing else. Quitting with a mark open
logs nothing, because it is still on. So the last of these lines says whether an update should wait. If
a quit fails, the marker is off in that run, but the mark is kept for the next start.
