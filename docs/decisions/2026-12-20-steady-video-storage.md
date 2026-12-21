# Give steady screen video up to a minute between key frames

This updates the steady trial only in [“2026-11-29: Encoder settings”](../../DECISIONS.md). Adaptive capture keeps its 30-second limit.

Even on an idle screen, steady capture needs a real sample for each accepted time. The frame reader verifies that time in the movie. Coverage also distinguishes a fresh observation from an earlier image. Skipping duplicate frames would lose that distinction. A second index of identical frames would add a new format for every reader to understand.

`SegmentEncoder` now lets HEVC reuse earlier pictures for up to 60 frames or 60 seconds, whichever comes first. This matches the existing MP4 fragment interval at one frame a second. The encoder can still insert key frames sooner. `FrameRecorder+Frames` selects this profile when it opens a steady segment. Quality stays at 0.6. Resolution, sample times, frame order, encryption, movie length and the existing readers all stay the same. Old movies need no conversion.

An exact lookup may decode up to a minute of frames. Longer intervals saved more bytes in a generated idle scene but increased the slowest lookup times. A screen that changes completely each second benefits less from a longer interval. Short segments might see no savings.

`SteadyStorageTests.swift` compares the original encoder settings with the steady settings through the same recorder. It measures the encrypted movie, coverage, all regular files in the recording folder, processing time and exact lookups after reopening. It checks the encoded times, frame rows, search, sharing proof, text pixels, a one-second event, replay and a forged timestamp. Run `swift test --no-parallel --filter steadyMoviesKeepEverySampleAndReopenAtTheExactTime` for the short case. Set `RECALL_MEASURE_STEADY_STORAGE=compact` for five minutes at 640 by 400, or `RECALL_MEASURE_STEADY_STORAGE=1` for five minutes at 1728 by 1116. These are generated screens and accelerated timestamps. They cannot estimate daily disk use on a particular Mac.
