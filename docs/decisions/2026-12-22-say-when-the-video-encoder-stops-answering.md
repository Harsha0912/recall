# Say when the video encoder stops answering

In one cloud test, macOS never came back from finishing a video. All displays share one queue of pictures, so no more video was saved, while the menu still said "Recording".

## What we chose

- **After 20 seconds without an answer, the status says "stopped" and why.** The menu then says in plain words that video isn't being saved, that text in pictures isn't read either, and to reopen Recall. The log gets one line.
- **It also says so when the encoder refuses three pictures or more for 20 seconds.** Before, each one was dropped without a word.
- **It says "some video" when the rest goes on:** an early save for a clip that got stuck, or one display of several that is refused.
- **A recorder that only doesn't answer yet gets softer words,** because it may still start by itself.
- **Time the Mac sleeps doesn't count.**

Text in pictures is part of it because reading that text uses the recorder's own newest picture. Text that apps give Recall directly goes on, and so does sound.

## What it doesn't do

It only says so. [Give up a video the encoder never finishes](2026-12-22-give-up-a-video-the-encoder-never-finishes.md) lets Recall record on by itself.

## Where to look

- `Sources/RecallScreen/FrameRecorder+Encoder.swift`, `videoNote` in `Sources/RecallApp/MenuModel.swift`
- `Tests/RecallScreenTests/StuckEncoderTests.swift`
