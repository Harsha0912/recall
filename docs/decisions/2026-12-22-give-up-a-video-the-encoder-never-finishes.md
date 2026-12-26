# Give up a video the encoder never finishes

Recall already says so when the video encoder stops answering. This lets it record on by itself.

## What we chose

- **Each call to the encoder gets 60 seconds.** Then Recall gives up that one video and records on. A normal save takes about a tenth of a second, so 60 seconds leaves a lot of room for a small, busy Mac. Time the Mac sleeps doesn't count.
- **A late answer is thrown away.** Nothing is saved later, so nothing can come back after a pause or Delete Recent.
- **Pictures from before a pause never start a new video after it.** Otherwise an old picture could look as if it stayed on screen during the pause.
- **Videos end when capture stops, not when the encoder answers.** Otherwise the last picture before a screen lock could look as if it stayed on screen all night.
- **With three encoders stuck at once, no new video starts** until one answers or Recall is reopened, so they can't pile up.
- **The menu says that Recall is trying again by itself.** Once a new picture has been kept, it says that some video wasn't saved and that Recall is recording again, until the next video is saved. The log says how many seconds were lost.

## What it costs

- The video that was given up, up to 5 minutes on one display.
- Up to a minute on the other displays, because all share one queue. It keeps the newest 16 or more pictures.
- When several displays get stuck one after the other, each takes up to a minute.
- A save that would have worked after more than 60 seconds.
- Quitting still waits at most 10 seconds for the recorder. Video that isn't saved by then is lost, as before.

## Not covered

Creating an encoder and cancelling a video have no time limit. If one hangs, the status says "not answering". Pictures taken during a pause are still dropped.

## Where to look

- `Sources/RecallScreen/FrameRecorder+Encoder.swift`, `Tests/RecallScreenTests/StuckEncoderTests.swift`
