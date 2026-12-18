# Wait longer before each screen restart while the stream keeps stopping

When a screen stream stops by itself or fails to start, Visual record tries again after 2 seconds, then doubles the wait up to 60 seconds while the failures continue. Until now one kept frame reset that count. A stream that started, delivered one frame and stopped again was restarted every 2 seconds for as long as the fault lasted. Each restart takes a fresh window survey and opens a new capture stream for every display.

## The rule

- The failure count resets only when a capture session ran for at least 10 seconds before it ended. A kept frame alone no longer resets it.
- A shorter session or failed start adds one failure. A session that lasts at least 3 seconds gets a retry within 15 seconds. A failed start or a session of less than 3 seconds can still back off for up to a minute.
- "The displays changed" is not a failure. It restarts after the first wait and leaves the count as it was, so plugging in a screen or waking the Mac restarts as quickly as before.
- A pause, an away period or a stop still cancels a waiting restart. A change of recording state while a restart waits still starts capture at once, as before.
- One session runs at a time. A new start still waits for the previous stop to finish.

## Why 10 seconds

A model of the restart rule over one hour gives these numbers. It models the rule, not the app.

- A stream that dies 1 second after each start, after one frame: 1,200 starts before, 63 after.
- A stream that dies after 10, 20 or 45 seconds of capture: the same starts and the same uptime as before.
- One stop after a long healthy run, or a few display changes in a row: restarts after 2 seconds, as before.

The audio recorder resets its count after 30 seconds of running. A 30 second limit here would cut uptime for a stream that stops every 10 seconds from 83 to 15 percent and every 20 seconds from 91 to 27 percent. 10 seconds keeps those cases as they were and still stops the fast loop.

## What it costs

- Capping the wait at 15 seconds for a stream that stops every 5 seconds leaves about 25 percent uptime in the model. That is less than the 71 percent before this change. It preserves more of the recording than a full minute between these attempts would. The longer wait still limits churn when the service refuses a start or the first frame is followed by an immediate failure.
- After a run of short failures, the first long session resets the count only when it ends. Until then the status line shows the longer wait from the last failure.

This does not fix ScreenCaptureKit or its system service. It limits how often Recall asks for new streams while they keep failing.

## Where to look

- `Sources/RecallScreen/FrameRecorder+Capture.swift`: `RestartTiming`, `stopCapture` and `scheduleRestart`.
- `Sources/RecallScreen/ScreenCaptureFrameSource.swift`: the display change reason.
- `Tests/RecallScreenTests/RestartBackoffTests.swift`.
