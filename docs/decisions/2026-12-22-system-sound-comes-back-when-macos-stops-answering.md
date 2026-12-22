# System sound comes back when macOS stops answering

macOS runs screen and sound capture in its own process, `replayd`. When that process restarts, it can leave a call that was in progress without an answer. Since December 18, `SystemAudioInput` allowed only one such call at a time and refused every new start until it ended. A call that is never answered therefore kept system sound off until Recall restarted. In tests on cloud Macs with macOS 26.6, system sound did not come back in the four minutes the test watched.

This replaces that part of `2026-12-18-system-audio-gives-up-on-a-stalled-capture-call.md`. The rest still holds.

- **A late start, stop or window list is given up after 20 seconds, or after 5 when macOS has just dropped the stream.** That is on top of its own time limit. The next start is then allowed.
- **Calls can't pile up.** Each time a call is given up without a good answer in between, the next one waits twice as long, up to 2 minutes. After a long outage, sound can therefore take about 3 minutes to come back. A good answer sets it back to 20 seconds. In tests on cloud Macs, new calls were answered at once within seconds of the restart while others made at the same moment never were, so waiting longer for the lost one only makes the gap longer. A Mac that is only slow gets more time with each try.
- **A running stream is replaced** when its window list is given up, because the stream may belong to a process that is gone.
- **A filter change from an earlier stream stops blocking new ones after 45 seconds.** Within one stream there is still only one change at a time.

`StreamRecorder` starts the new stream with the retry it already had. Every start runs its own new privacy check, and only sound from after that check began is kept. An approval for a call's sound isn't extended by waiting.

The old stream delivers nothing. It is disconnected when it is given up, and a late answer only stops it. A late filter change isn't used for the new stream. A late window list is thrown away before the privacy check reads anything from it.

What it costs: a call macOS never answers stays behind in memory. With macOS stuck for a whole day, that is several hundred calls. If streams start but every filter change gets stuck, it can be about one a minute.
