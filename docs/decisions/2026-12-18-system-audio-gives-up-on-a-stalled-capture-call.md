# System audio gives up on a stalled capture call and stays silent

When the system's screen capture service is slow or stuck, three calls that `SystemAudioInput` makes could pile up or block recording for good. This change puts a limit on each of them. Every limit fails closed: system audio stays silent until a fresh privacy check finishes. No privacy rule changes.

## What went wrong

- **Window listings piled up.** A privacy check gives up after 5 seconds, but the window listing inside it keeps waiting, because cancelling the task does not stop a ScreenCaptureKit call. The next check, 2 seconds later, sent another listing. While the service was stuck, one more listing was left waiting about every 7 seconds.
- **A start that never returned blocked every later start.** `source.start` had no time limit. `StreamRecorder` stayed busy, so pausing, resuming and turning call mode off and on could not start system audio again, and the status said "system off" while call mode was on.
- **A filter that could not be updated never restarted the stream.** System audio stayed silent with "the system audio filter could not be updated", and the check retried every 2 seconds, but nothing replaced a stream that was broken inside the service.

## What we chose

- **One window listing at a time.** If a listing is still waiting after its check gave up, the next check fails at once with the same "the privacy check did not finish" result. It sends no new listing and writes no new error line. When the late listing ends, its result is thrown away, and one new check runs for the current session. A start that comes while the listing waits fails the same way, and `StreamRecorder` retries it with its usual waits.
- **A time limit on starting and stopping the stream.** `source.start` and `source.stop` now run under a 10 second limit (`sourceDeadline`). If a start runs out of time, the session ends, the source is told to stop in the background, and the start fails with "system audio capture did not respond". `StreamRecorder` then shows "waiting to retry" and retries with its usual waits. While a start or stop that ran out of time is still waiting, every new start fails at once with the same message and calls the source no more. So a stuck service holds at most one late start and one stop per input, and never two streams.
- **Restart after three failed filter updates in a row.** After the third failed update in one session, `SystemAudioInput` reports the stream as stopped. `StreamRecorder` stops it, waits as it does after any interruption, and starts again with a fresh privacy check. A successful update resets the count. Each session reports at most once.

None of this releases held audio, keeps an old check's answer or loosens the filter. Audio heard while a check is late, a filter is unknown or a start is late is dropped as before.

## What it costs

- If the service never answers a listing, start or stop, system audio stays silent until Recall restarts. The status says why. Before this change it also stayed silent, but it kept adding calls to the stuck service, or blocked the recorder.
- A start that takes longer than 10 seconds but would have worked is given up and tried again later.
- After a stuck call ends, system audio comes back at the next retry. That can take up to a minute, the longest retry wait.
- Each restart after failed updates adds some load on the service. A restart needs three failed updates first, which usually takes a few seconds of checks. When restarts follow each other closely, `StreamRecorder` waits longer before each one, up to a minute.
- A stop that runs out of time returns before the stream has stopped. No new stream starts until that stop ends.

## Where to look

- `Sources/RecallAudio/SystemAudioInput.swift`
- `Sources/RecallAudio/SystemAudioInput+Filter.swift`
- `Tests/RecallAudioTests/SystemAudioRecoveryTests.swift`
