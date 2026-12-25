# Recall benchmark results

Written 2026-11-29T05:55:46+00:00. See README.md for how these numbers are made.

When run_all.sh started: Started 2026-11-29T05:34:58+00:00, power: AC Power (battery 100%; finishing charge), Screenpipe not running. Note: Machine not idle: Docker Desktop (about 58% of one core), a virtual machine (about 20%) and Chrome were running, and a Swift build in another worktree may have been running. Screenpipe was not running; that was not caused by this benchmark, which never starts or stops it.

## Speech to text

Mode: full, machine: Apple M5 Max, macOS 26.5.1.
Started 2026-11-29T05:35:13+00:00, power: AC Power (battery 100%; finishing charge), Screenpipe not running. Note: Machine not idle: Docker Desktop (about 58% of one core), a virtual machine (about 20%) and Chrome were running, and a Swift build in another worktree may have been running. Screenpipe was not running; that was not caused by this benchmark, which never starts or stops it.

Whole-file runs: each engine gets the whole clip at once. Speed, CPU and memory are the median of three timed runs. RTF is processing time divided by audio length, so lower is faster, and it includes loading the model. RTF without load is an estimate that takes loading out (see README.md). WER comes from the first run. WER outside and in overlap split the errors by whether someone else was talking at the same moment (AMI only, LibriSpeech has one speaker at a time). Peak RSS misses memory on the GPU (Metal). Peak footprint counts it, but neither counts Neural Engine memory held by the system.

### Whole file: AMI meeting ES2004a, 10 minutes, four people who talk over each other (600 s)

| Engine | Model | Tier | Runs on | WER | Sub | Del | Ins | WER outside overlap | WER in overlap | RTF | RTF without load | CPU avg % | CPU peak % | Peak RSS MB | Peak footprint MB |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| fluidaudio-parakeet-v2 | v2 | light | Neural Engine (CoreML) | 16.4% | 38 | 176 | 4 | 7.6% | 43.9% | 0.006 | 0.006 | 85 | 116 | 210 | 152 |
| fluidaudio-parakeet-v3 | v3 | light | Neural Engine (CoreML) | 16.7% | 46 | 172 | 4 | 8.5% | 42.3% | 0.006 | 0.005 | 243 | 393 | 286 | 179 |
| parakeet-mlx-tdt-0.6b-v2 | mlx-community/parakeet-tdt-0.6b-v2 | heavy | GPU (MLX) | 20.3% | 50 | 217 | 3 | 10.4% | 50.1% | 0.007 | 0.006 | 59 | 168 | 924 | 6372 |
| whispercpp-base.en | base.en | light | GPU (Metal) | 23.6% | 74 | 230 | 11 | 14.0% | 51.7% | 0.008 | 0.006 | 97 | 164 | 475 | 576 |
| whispercpp-large-v3-turbo | large-v3-turbo | heavy | GPU (Metal) | 19.4% | 47 | 183 | 29 | 11.4% | 44.4% | 0.016 | 0.014 | 58 | 274 | 2101 | 2203 |
| whispercpp-small.en | small.en | light | GPU (Metal) | 22.5% | 61 | 233 | 6 | 13.7% | 48.3% | 0.012 | 0.011 | 71 | 241 | 972 | 1073 |
| whisperkit-base.en | base.en | light | Neural Engine (CoreML) | 27.2% | 71 | 284 | 7 | 18.2% | 54.0% | 0.007 | 0.006 | 146 | 215 | 384 | 518 |
| whisperkit-large-v3-turbo | large-v3-v20240930_turbo | heavy | Neural Engine (CoreML) | 21.3% | 44 | 233 | 7 | 12.6% | 48.3% | 0.030 | 0.028 | 56 | 114 | 660 | 703 |

These engines wrote different text across the three timed runs, so their score comes from the first run: whisperkit-base.en.

### Whole file: LibriSpeech test-clean, about 10 minutes, one person reading at a time (591 s)

| Engine | Model | Tier | Runs on | WER | Sub | Del | Ins | WER outside overlap | WER in overlap | RTF | RTF without load | CPU avg % | CPU peak % | Peak RSS MB | Peak footprint MB |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| fluidaudio-parakeet-v2 | v2 | light | Neural Engine (CoreML) | 1.8% | 17 | 5 | 4 |  |  | 0.003 | 0.002 | 108 | 140 | 140 | 82 |
| fluidaudio-parakeet-v3 | v3 | light | Neural Engine (CoreML) | 1.6% | 12 | 5 | 6 |  |  | 0.003 | 0.002 | 310 | 408 | 218 | 113 |
| parakeet-mlx-tdt-0.6b-v2 | mlx-community/parakeet-tdt-0.6b-v2 | heavy | GPU (MLX) | 1.4% | 15 | 2 | 3 |  |  | 0.008 | 0.006 | 60 | 177 | 923 | 6285 |
| whispercpp-base.en | base.en | light | GPU (Metal) | 2.3% | 26 | 3 | 5 |  |  | 0.009 | 0.008 | 101 | 146 | 475 | 576 |
| whispercpp-large-v3-turbo | large-v3-turbo | heavy | GPU (Metal) | 1.6% | 10 | 8 | 5 |  |  | 0.016 | 0.014 | 62 | 269 | 2099 | 2201 |
| whispercpp-small.en | small.en | light | GPU (Metal) | 1.8% | 21 | 2 | 3 |  |  | 0.014 | 0.013 | 76 | 239 | 1010 | 1111 |
| whisperkit-base.en | base.en | light | Neural Engine (CoreML) | 3.0% | 32 | 4 | 9 |  |  | 0.008 | 0.007 | 153 | 214 | 390 | 518 |
| whisperkit-large-v3-turbo | large-v3-v20240930_turbo | heavy | Neural Engine (CoreML) | 1.4% | 14 | 2 | 4 |  |  | 0.033 | 0.032 | 57 | 116 | 667 | 702 |

Every engine wrote the same text in all three timed runs.

### Chunked (live-like) transcription

Chunked (live-like) transcription. Each engine loads its model once and gets the clip one chunk at a time: fixed15 and fixed30 cut every 15 or 30 seconds, vad cuts at pauses found by the Silero voice activity detector (speech is split after 30 seconds, and a pause of half a second or more is sent only where a piece shorter than a second joins the next one), builtin is FluidAudio's own streaming mode (11 second chunks with 2 seconds of context on each side). Latency is the time from the end of a chunk to its text, with the clip played at normal speed and the model already loaded. builtin reports no per-chunk times, so its latency is empty. One run each, so treat small gaps as noise. See chunked.py.

| Clip | Engine | Chunking | Chunks | WER | Sub | Del | Ins | WER outside overlap | WER in overlap | Latency median s | Latency p95 s | RTF |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| ami_10min | fluidaudio-parakeet-v2 | builtin |  | 18.7% | 37 | 207 | 5 | 9.1% | 48.3% |  |  | 0.004 |
| ami_10min | fluidaudio-parakeet-v2 | fixed15 | 40 | 24.1% | 29 | 283 | 9 | 14.2% | 54.0% | 0.05 | 0.06 | 0.003 |
| ami_10min | fluidaudio-parakeet-v2 | fixed30 | 20 | 17.8% | 40 | 191 | 7 | 9.2% | 44.9% | 0.18 | 0.32 | 0.006 |
| ami_10min | fluidaudio-parakeet-v2 | vad | 113 | 27.5% | 40 | 323 | 4 | 18.5% | 54.8% | 0.04 | 0.04 | 0.007 |
| ami_10min | fluidaudio-parakeet-v3 | builtin |  | 21.0% | 36 | 238 | 6 | 13.0% | 46.5% |  |  | 0.006 |
| ami_10min | fluidaudio-parakeet-v3 | fixed15 | 40 | 25.4% | 44 | 274 | 21 | 17.1% | 51.7% | 0.06 | 0.09 | 0.005 |
| ami_10min | fluidaudio-parakeet-v3 | fixed30 | 20 | 18.5% | 38 | 196 | 13 | 10.7% | 44.1% | 0.20 | 0.53 | 0.008 |
| ami_10min | fluidaudio-parakeet-v3 | vad | 113 | 31.3% | 43 | 370 | 4 | 22.9% | 57.2% | 0.04 | 0.06 | 0.008 |
| ami_10min | whispercpp-large-v3-turbo | fixed15 | 40 | 27.3% | 35 | 313 | 16 | 18.8% | 53.0% | 0.18 | 0.23 | 0.012 |
| ami_10min | whispercpp-large-v3-turbo | fixed30 | 20 | 20.9% | 42 | 230 | 7 | 12.0% | 47.8% | 0.31 | 0.42 | 0.010 |
| ami_10min | whispercpp-large-v3-turbo | vad | 113 | 26.3% | 44 | 303 | 4 | 17.9% | 52.0% | 0.13 | 0.17 | 0.025 |
| ami_10min | whisperkit-large-v3-turbo | fixed15 | 40 | 34.7% | 40 | 409 | 13 | 25.0% | 62.7% | 0.77 | 3.24 | 0.072 |
| ami_10min | whisperkit-large-v3-turbo | fixed30 | 20 | 21.0% | 50 | 220 | 10 | 11.8% | 49.1% | 1.32 | 3.20 | 0.051 |
| ami_10min | whisperkit-large-v3-turbo | vad | 113 | 29.3% | 36 | 338 | 17 | 21.0% | 54.8% | 0.40 | 0.89 | 0.089 |
| librispeech_10min | fluidaudio-parakeet-v2 | builtin |  | 2.4% | 18 | 14 | 4 |  |  |  |  | 0.005 |
| librispeech_10min | fluidaudio-parakeet-v2 | fixed15 | 40 | 3.5% | 18 | 21 | 12 |  |  | 0.05 | 0.06 | 0.004 |
| librispeech_10min | fluidaudio-parakeet-v2 | fixed30 | 20 | 3.6% | 24 | 20 | 9 |  |  | 0.09 | 0.12 | 0.003 |
| librispeech_10min | fluidaudio-parakeet-v2 | vad | 117 | 2.0% | 20 | 2 | 8 |  |  | 0.04 | 0.05 | 0.008 |
| librispeech_10min | fluidaudio-parakeet-v3 | builtin |  | 10.7% | 16 | 131 | 10 |  |  |  |  | 0.009 |
| librispeech_10min | fluidaudio-parakeet-v3 | fixed15 | 40 | 18.9% | 12 | 246 | 20 |  |  | 0.07 | 0.29 | 0.008 |
| librispeech_10min | fluidaudio-parakeet-v3 | fixed30 | 20 | 3.9% | 18 | 27 | 12 |  |  | 0.15 | 0.47 | 0.008 |
| librispeech_10min | fluidaudio-parakeet-v3 | vad | 117 | 3.0% | 18 | 3 | 24 |  |  | 0.04 | 0.06 | 0.008 |
| librispeech_10min | whispercpp-large-v3-turbo | fixed15 | 40 | 5.6% | 27 | 37 | 19 |  |  | 0.20 | 0.23 | 0.014 |
| librispeech_10min | whispercpp-large-v3-turbo | fixed30 | 20 | 2.4% | 21 | 5 | 10 |  |  | 0.39 | 0.42 | 0.013 |
| librispeech_10min | whispercpp-large-v3-turbo | vad | 117 | 2.3% | 22 | 2 | 10 |  |  | 0.14 | 0.18 | 0.028 |
| librispeech_10min | whisperkit-large-v3-turbo | fixed15 | 40 | 4.8% | 18 | 40 | 12 |  |  | 0.77 | 0.85 | 0.055 |
| librispeech_10min | whisperkit-large-v3-turbo | fixed30 | 20 | 1.8% | 16 | 7 | 3 |  |  | 1.48 | 1.63 | 0.048 |
| librispeech_10min | whisperkit-large-v3-turbo | vad | 117 | 1.7% | 16 | 7 | 2 |  |  | 0.43 | 0.65 | 0.091 |

## Who spoke when (diarization)

Clip: ami_10min.wav (600 s), mode: full, machine: Apple M5 Max, macOS 26.5.1.
Started 2026-11-29T05:48:39+00:00, power: AC Power (battery 100%; finishing charge), Screenpipe not running. Note: Machine not idle: Docker Desktop (about 58% of one core), a virtual machine (about 20%) and Chrome were running, and a Swift build in another worktree may have been running. Screenpipe was not running; that was not caused by this benchmark, which never starts or stops it.

DER is the share of speech time labelled wrong, with a 0.25 s collar. Miss, false alarm and confusion add up to DER and come from the first timed run. Speed, CPU and memory are the median of three timed runs. RTF is processing time divided by audio length, so lower is faster, and it includes loading the models. RTF without load is an estimate that takes loading out (see README.md). Peak footprint counts GPU memory that RSS misses, but neither counts Neural Engine memory held by the system. sherpa-onnx-wespeaker uses the clustering threshold that tune_sherpa.py picked on a different meeting (AMI ES2002a). sherpa-onnx-wespeaker-oracle is told the real number of speakers, which Recall will never know, so it is a reference, not a comparable result.

| Diarizer | Setting | Runs on | DER | Miss | False alarm | Confusion | DER without overlap | Speakers (found / real) | RTF | RTF without load | CPU avg % | CPU peak % | Peak RSS MB | Peak footprint MB |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| fluidaudio-offline | offline | Neural Engine (CoreML) | 26.9% | 22.9% | 0.9% | 3.1% | 13.9% | 4 / 4 | 0.003 | 0.002 | 124 | 201 | 268 | 862 |
| fluidaudio-streaming | streaming | Neural Engine (CoreML) | 34.4% | 25.6% | 1.1% | 7.7% | 20.8% | 5 / 4 | 0.005 | 0.004 | 55 | 63 | 323 | 463 |
| sherpa-onnx-wespeaker | threshold=1.0 | CPU (ONNX Runtime) | 34.0% | 19.5% | 1.1% | 13.4% | 21.8% | 5 / 4 | 0.099 | 0.096 | 99 | 104 | 331 | 302 |
| sherpa-onnx-wespeaker-oracle | speakers=4 | CPU (ONNX Runtime) | 33.6% | 19.5% | 1.1% | 13.0% | 21.5% | 4 / 4 | 0.099 | 0.094 | 99 | 104 | 331 | 302 |

Every engine wrote the same speaker turns in all three timed runs.

## sherpa-onnx threshold sweep

sherpa-onnx clustering threshold sweep. Picked on ami_dev_10min (AMI ES2002a), the lowest dev DER: threshold 1.0. The scored-clip columns are shown for the record and were not used to pick.

| Threshold | Dev DER | Dev speakers (found / real) | Scored DER | Scored DER without overlap | Scored speakers (found / real) |
|---|---|---|---|---|---|
| 0.5 | 62.0% | 44 / 4 | 59.9% | 46.7% | 48 / 4 |
| 0.6 | 40.2% | 27 / 4 | 56.5% | 43.8% | 31 / 4 |
| 0.7 | 35.8% | 20 / 4 | 54.0% | 41.1% | 21 / 4 |
| 0.8 | 34.8% | 14 / 4 | 43.9% | 30.2% | 15 / 4 |
| 0.9 | 34.6% | 9 / 4 | 36.3% | 22.2% | 10 / 4 |
| 1.0 | 25.1% | 5 / 4 | 34.0% | 21.8% | 5 / 4 |
| 1.1 | 29.8% | 2 / 4 | 32.4% | 21.6% | 3 / 4 |
| 1.2 | 54.3% | 1 / 4 | 49.2% | 43.8% | 2 / 4 |

## How to read this

- WER is the share of words the engine got wrong. DER is the share of speech
  time where the diarizer named the wrong speaker, missed speech, or heard
  speech in silence. Lower is better for both.
- RTF is processing time divided by audio length. 0.05 means 10 minutes of
  audio took 30 seconds. Lower is faster. It includes loading the model,
  which Recall would do only once. "RTF without load" estimates the speed
  with loading taken out. Speed, CPU and memory are the median of three runs.
- CPU 100% means one core fully busy. Other apps running at the same time,
  Screenpipe in particular, push these numbers up.
- Peak RSS is a lower bound for engines on the GPU or Neural Engine, because
  memory used there is not always counted. Peak footprint (what Activity
  Monitor shows) counts GPU memory too, but not Neural Engine memory that
  the system holds.
- WER in overlap is the error rate on words said while someone else was
  talking. Most of every engine's deletions are there.
- The chunked table is closest to what Recall does live: the model stays
  loaded and gets the audio a chunk at a time. Latency is the wait from the
  end of a chunk to its text.
- The LibriSpeech clip is one person reading clearly. The AMI clip is four
  people talking over each other. Real recordings sit somewhere between.
- Tier says which Recall setting an engine is a candidate for. Light means
  an 8 GB MacBook Air. Heavy means a Mac with plenty of memory.
- Results come from one machine and one 10 minute meeting. Treat small gaps
  between engines as noise.
