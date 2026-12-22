# Try a recording source again when it fails to start

`LiveSources` started each source once, at launch and after every wake. If that start threw, the source stayed off until the next sleep and wake or a relaunch. Screen text is the one source this could happen to: its start reads the number of saved moments, so one failed database read switched it off. Locking and unlocking did not bring it back. `app-status.json` and `recall status` still said "recording", because they only knew that a start had been asked for.

The microphone, system audio and video already retry inside `AudioRecorder` and `FrameRecorder`, and their own status lines said so. The "Subsystems" line did not: it said "mic on" and "recording" while they waited.

What we chose:

- **`LiveSources` tries again by itself.** It waits 2 seconds, then 4, 8 and so on up to 60, the same waits as video and the local server. This covers any source whose start throws, not only screen text.
- **A retry waits its turn.** Paused, locked, another user, the screensaver and a wake with the display off all hold it, with no timer running. The change that ends the hold tries again at once. Sleep, stopping and quitting drop it at once, before the stop itself gets its turn, so a retry that is just finishing is never let go.
- **A retry starts the source as if Recall were paused, then gives it the real state.** A pause or lock that arrives while the start is still running is read before anything can be recorded. A source is never released on the state it had before the start.
- **Status reads the sources' own lines.** `SourceTrouble` picks out the ones that name a problem, and the "Subsystems" line says "not recording" for those. A failed screen text start also reaches the app as a failed capture, so its main state is "error" until text is captured again.

Only screen text, video and audio are read for that, and never after a stop. A read that was already waiting when the stop came can still delay it while the database is busy, as applying a lock already could. A source that is still stopping after a wake also reads "not recording".

What it costs: after a retry works, the first screen text read can come one capture interval later. The app reads the sources' lines every few seconds, so a microphone or video problem that starts or ends in the middle of a session can take about five seconds to reach the "Subsystems" line.

Starting as if paused also makes a source drop what a pause drops. For audio that includes clips waiting for words. Its start cannot throw today, so this never happens, but check it before making that start throw.

Another way was to ignore the failed count, since it is only shown in status. That fixes screen text alone and leaves the next source with the same trap.

Code: `Sources/RecallKit/LiveSources.swift`, `Sources/RecallKit/SourceTrouble.swift`, `Sources/RecallKit/LifecycleCoordinator.swift`. Tests: `Tests/RecallKitTests/StartRetryTests.swift`.
