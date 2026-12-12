# The system audio hold decides on the continuous clock

Issue 192. In call mode, `SystemAudioInput` holds system audio for a few seconds and then releases or drops it. Until now every one of those decisions compared wall-clock `Date` values: when a sample was heard, when a survey started, when a window opened, when a Core Audio output process started and stopped, how long the filter needs to settle, and from when `StreamRecorder` drops audio after a delete.

The wall clock can move by any amount while Recall runs: a time sync, a manual change, a time zone fix done the wrong way. When it moved, the hold went wrong in both directions:

- Set back during a survey, audio heard after the survey started looked older than the survey and was released by it, before any check had seen the app that made it.
- Set forward after the filter tightened, audio still arriving under the old filter looked newer than the settle time and was kept.
- Set back after the filter tightened, or after a delete, new audio looked older than the cutoff and was dropped until the wall clock caught up, up to an hour.
- Set back while a guarded browser played, the playing interval ended before it began. Building its range then stopped the app with a "Range requires lowerBound <= upperBound" error.

## What we do

- `AudioSamples` carries two times. `startedAt` is the wall time and goes into the database and the timeline. `heardAt` is a `ContinuousClock.Instant` and is used for every decision.
- The microphone and `ScreenCaptureAudioSource` stamp both when a buffer arrives, each minus the buffer's length.
- `SystemAudioInput` takes `now: () -> ContinuousClock.Instant` in place of `clock: () -> Date`. Survey times, window event times, former guard times, `OutputHistory` intervals and `HeldSystemAudio` all use it. `DropStretch` has optional ends in place of `distantPast` and `distantFuture`.
- `HeldSystemAudio.longestHold` and `filterSettleTime` are `Duration`s.
- `StreamRecorder` keeps "discarded until" and "running since" as instants. A failure count resets after 30 seconds of the continuous clock.

The continuous clock keeps counting through sleep, so a hold that spans sleep ages the same way it did with wall time when the wall clock is right. With a steady wall clock the same audio is released, dropped and silenced for the same reasons, and the counters do not change.

## What stays on the wall clock

Times that a person sees or that are stored: a chunk's `startedAt`, audio segment start and end, transcript segment times. `AudioChunker` also finds gaps between pieces by their wall times, so a wall clock jump starts a new chunk. That only affects where a stored chunk begins, not what is kept.

## Not verified

No real ScreenCaptureKit or microphone run with a clock change. The tests drive fake sources, a fake Core Audio watch and an injected clock.
