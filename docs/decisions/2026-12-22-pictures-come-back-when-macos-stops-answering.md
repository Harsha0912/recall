# Pictures come back when macOS stops answering

macOS runs screen capture in its own process, `replayd`. When that process restarts, it can leave a call that was in progress without an answer. The picture side waited for those calls without a limit. In tests on cloud Macs with macOS 26.6, one recorder stayed on the old stream's stop and another on the new stream's start, and no pictures came back for the four minutes the test watched.

`ScreenCaptureFrameSource` now gives up on a call that takes too long:

- **Stopping a stream:** 5 seconds. The stream was already disconnected before the stop was asked for, so it cannot deliver anything, even if it answers later. The open video is then saved.
- **Listing windows at the start, and starting a stream:** 15 seconds each. Every stream of that attempt is disconnected, and the start fails with "macOS stopped answering".
- **A window check, a filter change or a rate change while recording:** 20 seconds. The stream is then reported as stopped.

Right after a stream stopped by itself, the limits are shorter: 2 seconds for the stop (also after a start that was never answered), 5 seconds for the first start and 10 for the second. In tests on cloud Macs, new calls were answered at once within seconds of the restart, while others made at the same moment never were. Waiting longer for the lost one only makes the gap longer. From the third start the limit is 15 seconds again, so a Mac that is only slow still gets enough time.

`FrameRecorder` handles each of these like any other stopped stream. It saves the open video, waits, and starts again. The wait begins at 2 seconds and doubles up to a minute when attempts keep failing, so repeated restarts of `replayd` do not turn into a tight loop. When macOS stops answering, a stream must have run for a minute before the wait goes back to 2 seconds. Without that, a stream that starts well and then gets stuck would be replaced every 25 seconds for as long as it lasts. Each attempt is a full start with a new window list, new exclusions and a new filter. Nothing from the old stream is used, and a late window list never reaches the new stream. At a start it is thrown away before anything is read from it. While recording, it can only change records that were already set aside.

This replaces one rule from `2026-12-19-retire-each-display-before-waiting-for-stop.md`: a stalled stop now holds back a new stream for 5 seconds, not until it is answered.

What it costs: a call macOS never answers stays behind in memory, about one a minute for each display while macOS keeps failing. A start that would have worked after 15 seconds is tried again instead.
