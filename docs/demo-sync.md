# Check demonstration sync without playback

Use the first command for tones or the second for spoken cues with the Samantha voice. Install Samantha locally on macOS before running the speech command. Each speech process has ten seconds to produce a mono 16 kHz WAV. Both commands write temporary WAV files and remove them on exit. Neither starts capture, plays sound, loads a recognizer or opens Recall history.

```sh
swift test -j 4 --filter demoSync
RECALL_DEMO_SPEECH=1 swift test -j 4 --filter demoSync
```

## Scripted inputs

| Cue (ms) | Display and window | Mic | System |
| ---: | --- | --- | --- |
| 1000 | 1 · Notes | open atlas | ready |
| 3000 | 1 · Preview | check map | confirmed |
| 5000 | 2 · Slides | next slide | done |

Both eight-second audio tracks and the two synthetic display segments share a start time. The fixture places mic audio 12 ms after each cue and system audio 8 ms before it. Frames arrive 16 ms after each cue. The cursor and selection are display-local coordinates attached to the same synthetic frame as the window. All three share its timestamp.

## Reading the result

Require a passing test. For each track, expect three correct associations in sequence and four more after seeking through cues 3 → 1 → 2 → 3. Each audio line reports the recovered words and signed offset in milliseconds. The next line reports the paired display, window, frame offset and any mismatches. Expect +12 ms on mic, −8 ms on system and +16 ms on frames. These values check preservation of the injected timing. They say nothing about live capture latency.

The negative controls deliberately remove the middle cue from each decoded track, remove a selection, move the last frame to the wrong display and shift both timestamps of the first frame by 250 ms. Expect two surviving phrases per track, one missing selection, one display mismatch and one timing mismatch at +266 ms. A separate control moves only the middle frame’s stored movie offset from 3,016 to 3,266 ms. Its capture offset stays at +16 ms, so expect only a `movie offset` mismatch. The test also checks that changing transcript text preserves the audio range and that switching its source invalidates that range.

## What runs

The test requires all 128,000 samples per track from `AudioFileReader`. It finds onsets in the decoded waveform and compares each clip against all six references with a sample tolerance of 0.0001. It constructs transcript records from the detected words and times. `MomentDetailTimeline.audioRange` validates each record. `MomentDetailModel.seek` clamps a request 100 ms before the scripted cue to the range start without attaching a player. The test identifies the waveform at that position and selects the closest frame from the display and ordered frames returned by `MomentDetailTimeline.frames`.

For each selected frame, `ExactFrameImage.position` checks the stored movie offset against elapsed capture time. The test compares the result with `SegmentEncoder.presentationTime` at the encoder’s 1,000 ticks per second. The fixture supplies frame metadata directly and decodes no movie pixels. Actual display capture, hardware playback, recognition quality, revision delivery and full-history versus selected-range playback need separate checks.
