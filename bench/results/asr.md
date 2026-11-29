Clip: ami_10min.wav (600 s), mode: full, machine: Apple M5 Max, macOS 26.5.1.
Started 2026-11-29T04:55:50+00:00, power: AC Power (battery 82%; charging), Screenpipe not running. Note: Machine not idle: a Swift build in another worktree may have been running, and a virtual machine used about 40% of one core when the run started.

Speed, CPU and memory are the median of three timed runs. RTF is processing time divided by audio length, so lower is faster, and it includes loading the model. RTF without load is an estimate that takes loading out (see README.md). WER comes from the first run. WER outside and in overlap split the errors by whether someone else was talking at the same moment. Peak RSS misses memory on the GPU (Metal). Peak footprint counts it, but neither counts Neural Engine memory held by the system.

| Engine | Model | Tier | Runs on | WER | Sub | Del | Ins | WER outside overlap | WER in overlap | RTF | RTF without load | CPU avg % | CPU peak % | Peak RSS MB | Peak footprint MB |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| fluidaudio-parakeet-v2 | v2 | light | Neural Engine (CoreML) | 16.4% | 38 | 176 | 4 | 7.6% | 43.9% | 0.006 | 0.006 | 86 | 127 | 212 | 154 |
| fluidaudio-parakeet-v3 | v3 | light | Neural Engine (CoreML) | 16.7% | 46 | 172 | 4 | 8.5% | 42.3% | 0.006 | 0.005 | 259 | 423 | 285 | 177 |
| parakeet-mlx-tdt-0.6b-v2 | mlx-community/parakeet-tdt-0.6b-v2 | heavy | GPU (MLX) | 20.3% | 50 | 217 | 3 | 10.4% | 50.1% | 0.007 | 0.006 | 58 | 232 | 925 | 6373 |
| whispercpp-base.en | base.en | light | GPU (Metal) | 29.3% | 60 | 320 | 11 | 19.2% | 58.2% | 0.005 | 0.005 | 95 | 163 | 427 | 528 |
| whispercpp-large-v3-turbo | large-v3-turbo | heavy | GPU (Metal) | 28.8% | 30 | 348 | 6 | 20.5% | 54.6% | 0.010 | 0.008 | 61 | 252 | 2097 | 2198 |
| whispercpp-small.en | small.en | light | GPU (Metal) | 27.5% | 43 | 318 | 5 | 17.1% | 58.0% | 0.009 | 0.007 | 68 | 246 | 922 | 1023 |
| whisperkit-base.en | base.en | light | Neural Engine (CoreML) | 26.6% | 67 | 280 | 7 | 16.4% | 56.7% | 0.006 | 0.005 | 134 | 211 | 383 | 518 |
| whisperkit-large-v3-turbo | large-v3-v20240930_turbo | heavy | Neural Engine (CoreML) | 21.0% | 31 | 242 | 7 | 11.0% | 51.4% | 0.026 | 0.024 | 53 | 117 | 661 | 702 |

Every engine wrote the same text in all three timed runs.
