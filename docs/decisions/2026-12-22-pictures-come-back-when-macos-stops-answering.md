# Pictures come back when macOS stops answering

macOS runs screen capture in its own process, `replayd`. When that process restarts, it can leave a call that was in progress without an answer. The picture side waited for those calls without a limit. In tests on cloud Macs with macOS 26.6, one recorder stayed on the old stream's stop and another on the new stream's start, and no pictures came back for the four minutes the test watched.

`ScreenCaptureFrameSource` now gives up on a call that takes too long:

- **Stopping a stream:** 5 seconds. The stream was already disconnected before the stop was asked for, so it cannot deliver anything, even if it answers later. The open video is then saved.
- **Listing windows at the start, and starting a stream:** 15 seconds each. Every stream of that attempt is disconnected, and the start fails with "macOS stopped answering".
- **A window check, a filter change or a rate change while recording:** 20 seconds. The stream is then reported as stopped.

`FrameRecorder` handles each of these like any other stopped stream. It saves the open video, waits, and starts again. The wait begins at 2 seconds and doubles up to a minute when attempts keep failing, so repeated restarts of `replayd` do not turn into a tight loop. Each attempt is a full start with a new window list, new exclusions and a new filter. Nothing from the old stream is used.

This replaces one rule from `2026-12-19-retire-each-display-before-waiting-for-stop.md`: a stalled stop now holds back a new stream for 5 seconds, not until it is answered.

What it costs: a call macOS never answers stays behind in memory, at most a few each minute while macOS keeps failing. A start that would have worked after 15 seconds is tried again instead.
