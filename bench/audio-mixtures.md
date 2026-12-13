# What the synthetic audio comparison found

A multi-delay echo filter removed the repeated playback phrases from the microphone in this test. It kept all 40 target words, including speech over the simulated lyrics. It did not remove the ambient lyrics proxy. Keep it experimental until tests with real rooms, singing and clock drift establish the tradeoff.

## Recognition

The [offline procedure](README.md#compare-music-and-speech-offline) produced 10 scenes, 16 tracks and four variants per track. Only 39 of the 64 rows had distinct PCM. Identical PCM shared one transcription. The counts are paired comparisons. They do not represent 64 independent recordings.

| Microphone treatment | Target words kept | Other words | Shared two-word phrases |
| --- | ---: | ---: | ---: |
| Original | 36/40 | 188 | 170 |
| Single-delay echo removal | 40/40 | 187 | 170 |
| Spectral enhancement | 40/40 | 187 | 170 |
| Multi-delay echo removal | 40/40 | 8 | 0 |

The podcast contributed 166 of the original 170 repeated phrases, and the call contributed four. The multi-delay candidate eliminated both. Each method produced eight unwanted words on the ambient lyrics proxy, which has no reference track. Instrumental music alone produced no words. The original microphone missed four local words when the simulated lyrics came from the speakers.

All four direct audio results retained 184 of 186 wanted words with ten extra words. Eight came from the simulated lyrics and two from the podcast. Both echo candidates passed the direct channel through unchanged. Missing or incorrectly synchronized playback is a separate problem. A shared phrase counts once per scene, even if it occurs repeatedly. This is a transcript overlap measure before indexing.

## Processing cost

Per microphone track in milliseconds. The sample includes four no-reference tracks. With ten tracks, the nearest-rank 95th percentile is the slowest sample. The podcast lasted 50.85 seconds, the other scenes 5.32 seconds each.

| Treatment | Median filter CPU | 95th CPU | Median elapsed | 95th elapsed |
| --- | ---: | ---: | ---: | ---: |
| Original | 0.01 | 0.02 | 0.02 | 0.09 |
| Single-delay echo removal | 8.27 | 116.29 | 41.57 | 595.75 |
| Spectral enhancement | 15.67 | 143.90 | 75.97 | 691.64 |
| Multi-delay echo removal | 19.24 | 314.14 | 33.63 | 553.07 |

Across the 39 distinct clips the separate transcription process used 501 ms median CPU and 1,091 ms at the 95th percentile. Elapsed time was 1,882 ms and 3,180 ms respectively. Measurements include process startup and model loading. They exclude accelerator time from CPU. The first 34 clips retained their original timings when the five new waveforms were added. These measurements are sensitive to host load and cannot predict live power use or streaming delay.

## Reproduction and limits

The run used Python 3.13.5, NumPy 2.5.5, SciPy 1.18.1, FluidAudio 0.18.3 and the local English Parakeet v2 model. Inputs were previously generated ElevenLabs speech clips, mono at 16 kHz. No recorded conversations were used. Regenerating a voice can change the audio. The SHA-256 values below identify the exact WAV inputs for this run.

| Fixture | SHA-256 |
| --- | --- |
| control | `60decd46859acd1d167bf1ae7272e7bd2b6803dc00d46ae0001b8535d8aec584` |
| included | `fbbf02b0d1dddfad4856a381edf0512bfc977491faeb3dbdf780a986837bf2f9` |
| meeting | `cdef69bc2aab19395c66b3981fb5970e1f8a6c372e7de9d34f39037474e43272` |

The main test adds delayed playback with one reflection, stationary gains and low noise. The separate signal tests vary delays and gains, and check that unrelated playback preserves a quiet local signal. No audio was played aloud. The simulated lyrics are speech over an instrumental, and overlapping phrases use the same voice. Full-clip filtering can take advantage of future samples. A follow-up should test short streaming windows, independent clocks, unrelated references, different speakers, natural singing and speech lost during double talk before considering a recording change.
