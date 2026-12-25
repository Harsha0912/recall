# Speech-to-text and diarization benchmark

Recall will transcribe audio on the Mac itself and work out who spoke when. Before we pick engines, we want real numbers from our own machines, not from blog posts. These scripts run several open-source engines on the same two 10 minute recordings: a four-person meeting where people talk over each other (the hard case) and an audiobook clip with one clear reader (the easy case).

The speech-to-text half measures four things for each engine:

- **WER** (word error rate). The share of words the engine got wrong. Lower is better. Next to it, the table splits WER into words said while nobody else was talking and words said over someone else. See [Why every engine drops so many words](#why-every-engine-drops-so-many-words).
- **RTF** (real-time factor). Processing time divided by audio length. 0.05 means 10 minutes of audio took 30 seconds.
- **CPU**, average and peak, as a percentage where 100 means one core fully busy.
- **Peak RAM**, twice: resident memory (RSS) and physical footprint, the number Activity Monitor shows. Footprint also counts GPU memory, which RSS misses.

Each engine gets three timed runs on each clip. Speed, CPU and memory are the median of the three. WER comes from the first run, and the table says if a later run wrote different text.

A third table, "Chunked (live-like) transcription", feeds the meeting and the audiobook clip to the top engines a chunk at a time with the model kept loaded, the way Recall will during a meeting, and adds the wait from the end of each chunk to its text. See [The chunked test](#the-chunked-test).

The diarization half (who spoke when) measures **DER** (diarization error rate, the share of speech time labelled wrong) plus the same speed, CPU and RAM numbers. It uses the reference `.rttm` speaker turns that `prepare_data.py` writes. See [Diarization](#diarization) below.

## What you need

- A Mac with Apple Silicon and Xcode installed (FluidAudio is built from source with `swift build`).
- [Homebrew](https://brew.sh), then:

  ```bash
  brew install uv ffmpeg whisper-cpp whisperkit-cli
  ```

  The chunked test also builds a small Swift tool in `chunked/` the first time, which fetches FluidAudio and WhisperKit from GitHub.

Nothing needs an account or an API key. Every model downloads from a public Hugging Face repo or a GitHub release.

## Run it

```bash
cd bench
./run_all.sh --smoke   # quick check of both halves on the 60 second clip
./run_all.sh           # the real benchmark on both 10 minute clips
```

`run_all.sh` prepares the data, runs `run_asr.sh` and `run_diarization.sh`, then writes `results/RESULTS.md` with both tables and a short note on how to read them. Plug the laptop in for the full run. You can also run each half on its own:

```bash
./run_asr.sh --smoke   # speech to text only, about a minute after the first download
./run_asr.sh
./run_diarization.sh --smoke
./run_diarization.sh
```

Other options, which both `run_asr.sh` and `run_diarization.sh` accept:

```bash
./run_asr.sh --list                                      # print engine ids
./run_asr.sh --engines whispercpp-base.en,fluidaudio-parakeet-v3
./run_diarization.sh --engines fluidaudio-offline
```

Results land in `results/asr.json` and `results/diarization.json` (every number) and in `results/asr.md` and `results/diarization.md` (tables you can paste). These small files are committed, so the repo keeps the last full run. The per-engine folders under them (hypotheses and per-run timing) are git-ignored. A `--smoke` run writes the same files under `results/smoke/` instead, which git ignores, so it never replaces the full results. A run with `--engines` measures the chosen engines like a full run, but writes to `results/partial/`, which git ignores too. With `--smoke` as well, it is a smoke run of those engines.

Each run starts by recording the power source and battery line from `pmset -g batt`, the UTC time, and whether Screenpipe is running. Those go into the JSON and the first line of every table. Add your own note with `BENCH_NOTE`, for example `BENCH_NOTE="Xcode was building" ./run_all.sh`.

The first run downloads about 7.5 GB in total (the heavy models are about 1.6 GB each, LibriSpeech test-clean is 350 MB) and builds FluidAudio and the chunked tool for a few minutes. `--smoke` runs only four speech-to-text engines (whispercpp-base.en, whisperkit-base.en, parakeet-mlx-tdt-0.6b-v2 and fluidaudio-parakeet-v3) on the 60 second clip and skips the chunked test, so it never downloads the large-v3-turbo models, small.en or FluidAudio's Parakeet v2. It still prepares every clip, so the data downloads are the same. Diarization still runs every diarizer, on the 60 second clip. Everything goes into `bench/.cache`, which git ignores. Delete that folder to get the disk space back.

## What each step does

`run_asr.sh` does these steps in order. You can run each one by hand.

1. **Install Python packages.** `uv sync --all-groups` reads `pyproject.toml` and `uv.lock`, which pin exact versions, and installs them into `bench/.venv`.
2. **Prepare the data.** `uv run python prepare_data.py` downloads two AMI meetings, the AMI annotation zip and LibriSpeech test-clean, then writes the clips into `.cache/clips/`. Each clip has a `.wav` (16 kHz mono) and a `.txt` reference transcript. AMI clips also get a `.rttm` file with speaker turns and a `.words.tsv` file with the time and speaker of every word.
3. **Record conditions.** `conditions.py` saves the power source, battery state, time and whether Screenpipe runs.
4. **Warm up each engine.** Each engine runs once on a 10 second clip, untimed. This downloads the model, builds FluidAudio if needed, and lets macOS compile CoreML models for the Neural Engine. Without it the first engine would look slow for reasons that have nothing to do with transcription. An engine that fails here gets no timed runs and shows up as failed in the table.
5. **Timed runs.** For each clip, `measure.py` starts the engine and samples the whole process tree five times a second. It records wall time, average and peak CPU, peak RSS and peak physical footprint into `timing-1.json`. This happens three times. Except in a smoke run, the engine then runs three more times on the 60 second clip, for the load-free speed estimate below.
6. **Score.** `score_wer.py` compares the first run's text with the reference and writes `wer.json`.
7. **Chunked test.** `chunked.py` runs the top engines chunk by chunk (not in a smoke run).
8. **Summarize.** `summarize.py` gathers every engine into `results/asr.json` and `results/asr.md`.

Per-engine files stay in `results/asr/whole/<clip>/<engine id>/` and `results/asr/chunked/<clip>/` so you can read what each engine heard (`hypothesis.txt`).

## The engines

Each engine has a small script in `engines/`. They all take the same three arguments, so adding an engine means adding one script and one line in `run_asr.sh`:

```bash
engines/<runner>.sh <model> <input.wav> <output.txt>
```

| Engine id | Runner | Runs on | Tier |
|---|---|---|---|
| whispercpp-large-v3-turbo | whisper.cpp (Homebrew build) | GPU (Metal) | heavy |
| whispercpp-small.en | whisper.cpp | GPU (Metal) | light |
| whispercpp-base.en | whisper.cpp | GPU (Metal) | light |
| whisperkit-large-v3-turbo | WhisperKit CLI | Neural Engine (CoreML) | heavy |
| whisperkit-base.en | WhisperKit CLI | Neural Engine (CoreML) | light |
| parakeet-mlx-tdt-0.6b-v2 | parakeet-mlx (Python, MLX) | GPU | heavy |
| fluidaudio-parakeet-v3 | FluidAudio CLI | Neural Engine (CoreML) | light |
| fluidaudio-parakeet-v2 | FluidAudio CLI | Neural Engine (CoreML) | light |

"Heavy" means a candidate for Macs with plenty of memory. "Light" means a candidate for an 8 GB MacBook Air. Parakeet MLX is marked heavy because its RSS is around 1.4 GB, while the same model through FluidAudio stays near 200 MB.

Every engine runs in English with no prompt and with its own default settings. whisper.cpp uses its default of 4 CPU threads alongside the GPU. Both Whisper runners keep timestamps on, which is their default. The next section says why that matters.

### whisper.cpp settings

The first version of `engines/whisper_cpp.sh` passed `-nt` (no timestamps), because we only wanted plain text. That one flag broke whisper.cpp on long audio, and it took two rounds to find.

**Round one.** With `-nt`, large-v3-turbo scored 73.4%. After about five minutes it wrote "I'm thinking on my feet" 21 times and "I'm going to ask you to go first" 11 times, and nothing else. whisper.cpp feeds the text it already wrote into the next 30 second window as a prompt, so one bad window kept repeating. `--max-context 0` turns that prompt off and stopped the loop, which brought it to 28.8%.

**Round two.** 28.8% was still far behind WhisperKit running the same weights (21.0%), with 348 deletions against 242. Counting deletions per 30 seconds of the clip showed where they were:

| Seconds into the clip | 240 to 270 | 450 to 480 | 570 to 600 | rest of the clip |
|---|---|---|---|---|
| Reference words | 64 | 135 | 123 | 1,028 |
| whisper.cpp deletions (`-nt -mc 0`) | 28 | 48 | 100 | 189 |
| WhisperKit deletions | 28 | 50 | 26 | 155 |

whisper.cpp lost 100 of the 123 words in the last window, plus small amounts everywhere else. These counts come from a word-by-word alignment, so they add up to a little more than the Del column in the next table. With `-nt`, Whisper writes each 30 second window as one block of text with no timestamps, so the decoder cannot say where in the window it stopped. When it ends early, the rest of that window is gone. With timestamps on, whisper.cpp moves forward by the timestamp the model last predicted, the way Whisper was trained, so the next window starts where the text stopped.

Everything else I tried left the `-nt` result exactly where it was. The model file is the unquantised f16 build (the ggml header says type 1).

| whisper.cpp 1.8.4, large-v3-turbo, 10 minute AMI clip, single runs | WER | Del |
|---|---|---|
| `-nt` (first version) | 73.4% | 737 |
| `-nt --max-context 0` | 28.8% | 348 |
| `-nt --max-context 0 --no-fallback` | 28.8% | 348 |
| `-nt --max-context 0 --no-speech-thold 0.9` | 28.8% | 348 |
| `-nt --max-context 0 --entropy-thold 2.8` | 28.8% | 348 |
| `-nt --max-context 0 --vad` (Silero VAD v5.1.2) | 28.6% | 348 |
| timestamps on, `--max-context 0` | 23.3% | 281 |
| timestamps on, defaults (what the table uses) | 19.4% | 183 |
| WhisperKit, timestamps off (first version) | 21.0% | 242 |
| WhisperKit, timestamps on (what the table uses) | 21.3% | 233 |

The small models moved the same way. small.en went from 27.3% to 22.5% and base.en from 27.6% to 23.6% once timestamps were on. With timestamps on, the default prompt did not loop on any model here, and turning it off made large-v3-turbo worse (23.3% against 19.4%). So whisper.cpp now runs on its defaults with timestamps on. WhisperKit barely changed either way, but it now keeps timestamps on too, so both Whisper runners decode the same way.

I tried the built-in VAD on all three models in round one. It did not stop the loop by itself, and it cost base.en and small.en 6 to 12 points. No whole-file row uses VAD. The chunked test below has its own VAD condition.

Is the whisper.cpp row fair now? I think so. It is the library's default decoding and lands within two points of WhisperKit on the same weights. whisper.cpp 1.9.6 is out and Homebrew has 1.8.4 installed here. I did not upgrade it, because the cause turned out to be our flag, not the version.

## How to read the numbers

**WER uses a normalizer.** Before scoring, both texts go through the English text normalizer from OpenAI's Whisper project (the `whisper-normalizer` package). It lowercases, strips punctuation, writes numbers one way, and drops fillers like "um" and "uh". This is the usual way to compare Whisper-style engines. Without it, "Okay." against "okay" would count as an error.

**The reference is what people said, including false starts.** It comes from the AMI word-level annotations. We keep every `<w>` word and drop punctuation tokens and non-speech events such as laughter, coughs and pauses. Words cut off mid-way (marked `trunc` in AMI) stay in, so engines that skip them lose a little.

**RSS is a lower bound for GPU and Neural Engine engines.** Model weights that live in Metal buffers or in the Neural Engine's memory are not always counted in a process's RSS. Use the footprint column instead when comparing across backends.

**RTF includes loading the model.** Recall loads a model once and keeps it, so the real speed is a bit better than RTF says. "RTF without load" estimates that speed. Except in a smoke run, each engine also runs on the 60 second clip, which is the first minute of the 10 minute clip. Loading takes about the same time for both, so (10 minute time minus 60 second time) divided by 540 seconds is the speed on audio alone. It is an estimate and can come out a little off when the two times are close. On the smoke run, which only has the 60 second clip, the column stays empty.

**Peak footprint is the better memory number.** `measure.py` reads each process's lifetime peak "physical footprint" from macOS (`proc_pid_rusage`, no sudo) and adds them up for the process tree. This is the figure Activity Monitor shows in its Memory column, and it matches `/usr/bin/time -l`'s "peak memory footprint" (6,371 MB against 6,356 MB for parakeet-mlx). It counts memory the GPU uses for the process, which RSS misses. That is why parakeet-mlx shows about 900 MB of RSS but over 6 GB of footprint. It can come out lower than RSS for engines that map large read-only model files, because footprint leaves out clean file pages the OS can drop. It does not count memory that system services hold for the process, so Neural Engine buffers owned by the system's ANE service may be missing for the CoreML engines.

**Other apps skew CPU numbers.** Anything else running, Screenpipe in particular, adds load and can slow engines down. The table header says whether Screenpipe was running and what the Mac drew power from. Close other recorders before a run you plan to keep.

## Dataset and license

The meeting audio and transcripts come from the [AMI Meeting Corpus](https://groups.inf.ed.ac.uk/ami/corpus/), meetings ES2004a (scored) and ES2002a (dev, only for tuning sherpa-onnx), headset mix, with the manual annotations release 1.6.2. AMI is licensed under [Creative Commons Attribution 4.0](https://creativecommons.org/licenses/by/4.0/). Credit goes to the AMI Consortium. The reference paper is:

> Jean Carletta et al. "The AMI Meeting Corpus: A Pre-Announcement." Machine Learning for Multimodal Interaction, 2005.

We use a fixed window from 2:00 to 12:00 of ES2004a (600 seconds, 1,311 reference words, four speakers, 389 of the words said over someone else). The smoke clip is 2:00 to 3:00. The dev clip is 2:00 to 12:00 of ES2002a, a different meeting with different people (1,297 words, 265 overlapped). We never commit the audio. `prepare_data.py` downloads it each time.

The clean-speech clip comes from [LibriSpeech](https://www.openslr.org/12/) test-clean (CC BY 4.0, Panayotov et al., "LibriSpeech: an ASR corpus based on public domain audio books", ICASSP 2015). `prepare_data.py` takes speakers 1089 and 1188, in file order, and joins their utterances with 0.3 seconds of silence between them until the next one would pass 10 minutes: 72 utterances, 591 seconds, 1,473 words. Its transcripts are upper case with no punctuation, which the normalizer evens out. I picked LibriSpeech over TED-LIUM because TED-LIUM's CC BY-NC-ND licence adds questions we do not need to answer.

The AMI server sometimes answers "403 Forbidden" for a few seconds at a time. `prepare_data.py` retries, so a run may pause there briefly.

## Results

Apple M5 Max, 64 GB, macOS 26.5.1. Started 2026-11-29T05:35:13+00:00, power: AC Power (battery 100%; finishing charge), Screenpipe not running. Note: Machine not idle: Docker Desktop (about 58% of one core), a virtual machine (about 20%) and Chrome were running, and a Swift build in another worktree may have been running. Screenpipe was not running; that was not caused by this benchmark, which never starts or stops it.

Each whole-file speed and memory number is the median of three runs. All three runs wrote the same text for every engine except whisperkit-base.en on the AMI clip, where the runs differed, so its WER comes from the first run.

### Whole file, AMI meeting (four people, 10 minutes)

1,333 reference words after the normalizer (1,311 before it).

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

### Whole file, LibriSpeech (one reader at a time, 10 minutes)

1,473 reference words. LibriSpeech has no word timings per speaker, and only one person talks at a time, so the overlap columns are empty.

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

### Chunked (live-like) transcription

See [The chunked test](#the-chunked-test) for how this works. Latency is in seconds from the end of a chunk to its text, with the model already loaded.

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

What stands out:

- On clean speech every engine except the two base.en models scores between 1.4% and 1.8% as a whole file. The engines only separate on the meeting, where people talk over each other.
- On the meeting, Parakeet through FluidAudio is still the most accurate whole-file engine (16.4% and 16.7%), the fastest, and the smallest (152 and 179 MB footprint).
- In the chunked test, 30 second chunks matched or beat 15 second chunks for every engine on both clips. The only tie is Parakeet v2 on LibriSpeech (3.6% against 3.5%). With 15 second chunks, Parakeet and WhisperKit sometimes returned nothing for a chunk full of speech: Parakeet v3 did that for 4 of the 40 LibriSpeech chunks, which is why it scores 18.9% there.
- Cutting at pauses with the voice activity detector works on clean speech (Parakeet v2 2.0%, WhisperKit 1.7%) and hurts on the meeting for every engine. The detector treats 14% of the meeting's reference words as silence (quiet speakers and backchannels), so they never reach the engine.
- With 30 second chunks on the meeting, Parakeet v2 scores 17.8% with a median wait of 0.18 s. whisper.cpp large-v3-turbo scores 20.9% at 0.31 s. WhisperKit large-v3-turbo scores 21.0% but waits 1.32 s on median and 3.20 s at the 95th percentile.
- Parakeet v3 is worse than v2 in every chunked condition, and FluidAudio's own streaming mode with v3 dropped 131 words of clean speech (10.7%) where v2 dropped 14 (2.4%).
- whisper.cpp large-v3-turbo went from 73.4% to 19.4% once timestamps were on. See [whisper.cpp settings](#whispercpp-settings).
- parakeet-mlx runs the same v2 model as FluidAudio, but its footprint is 6.4 GB, because MLX keeps its buffers on the GPU.

### Smoke run, 60 second clip

This table comes from the earlier version of the scripts: one timed run, no footprint, no overlap split. Apple M5 Max, macOS 26.5.1, on battery, with Screenpipe running. With only 148 reference words, one wrong word moves WER by about 0.7 points, so do not rank engines from it. whisper.cpp ran with the old `-nt` flag here.

| Engine | Model | Tier | Runs on | WER | Sub | Del | Ins | RTF | CPU avg % | CPU peak % | Peak RSS MB |
|---|---|---|---|---|---|---|---|---|---|---|---|
| fluidaudio-parakeet-v2 | v2 | light | Neural Engine (CoreML) | 3.9% | 3 | 3 | 0 | 0.011 | 51 | 102 | 114 |
| fluidaudio-parakeet-v3 | v3 | light | Neural Engine (CoreML) | 3.9% | 3 | 2 | 1 | 0.011 | 149 | 298 | 216 |
| parakeet-mlx-tdt-0.6b-v2 | mlx-community/parakeet-tdt-0.6b-v2 | heavy | GPU (MLX) | 4.6% | 4 | 3 | 0 | 0.029 | 96 | 152 | 1449 |
| whispercpp-base.en | base.en | light | GPU (Metal) | 8.5% | 5 | 8 | 0 | 0.022 | 57 | 125 | 390 |
| whispercpp-small.en | small.en | light | GPU (Metal) | 6.5% | 3 | 6 | 1 | 0.029 | 60 | 99 | 888 |
| whisperkit-base.en | base.en | light | Neural Engine (CoreML) | 11.1% | 6 | 10 | 1 | 0.018 | 109 | 189 | 213 |

### Why every engine drops so many words

On the meeting, every engine has far more deletions than substitutions, 172 to 284 against 38 to 75. I checked three explanations against the AMI word timings. The numbers come from aligning each engine's whole-file text with the reference word by word.

**Filler words are a small part of it.** The reference has 62 "um", "uh", "mm-hmm", "mm" and "hmm". The Whisper normalizer deletes those from both the reference and the engine's text, so they never count. It keeps "okay" (30), "yeah" (25) and "right" (8), which is 4.7% of the reference. Engines drop 24 to 39 of those 63 words. Taking them out of both sides lowers WER by only 1.1 to 2.3 points.

**Overlapped speech is most of it.** 389 of the 1,311 reference words (30%) are said while another person is saying a word, by the AMI timings. Engines delete 37% to 48% of those words, against 4% to 12% of the words said alone. Between 60% and 78% of each engine's deletions fall in overlap. The "WER in overlap" column shows the same thing: 42% to 54% in overlap, 7.6% to 18.2% outside it. For Parakeet v2 the split is 7.6% against 43.9%. On LibriSpeech, where nobody talks over anyone, the same engines score 1.4% to 3.0%.

**The reference interleaves people.** `prepare_data.py` sorts every word by start time, so when two people talk at once their words alternate in the reference. An engine writes one stream of text. Even a perfect transcript of both speakers would come out in a different order and lose points. Here is Parakeet v2 at about 4:23 into the clip. Each reference word has its speaker letter, `*` marks overlap, and `D` marks a deleted word:

```
REF: crocodile/D going/B to/B be/B* yeah/C*
HYP: crocodile   ******* **** ***** yeah
                 D       D    D

REF: be/C* is/B* a/C* it/B* crocodile/C* going/B* to/B* be/B* well/C*
HYP: be    ***** a    ***** crocodile    but      ***** ***** *******
           D          D                  S        D     D     D

REF: it/C* was/C* it/C* was/C* it/B* is/B* an/C* going/B* to/B*
HYP: it    was    it    was    ***** ***** ***** ******** *****
                               D     D     D     D        D
```

Speaker C is presenting a drawing while B guesses over them ("is it a bird", "going to be"). The engine keeps C and drops B. A single-track recording of a room does this to every engine, so read WER outside overlap when you compare engines on clean speech, and WER in overlap when you care about crosstalk. The main WER stays the headline number, because Recall will hear crosstalk.

### The chunked test

The whole-file tables hand each engine all 10 minutes at once. Recall cannot do that during a meeting. It gets audio a piece at a time and wants text soon after each piece. `chunked.py` copies that for the four strongest engines: FluidAudio Parakeet v2 and v3, WhisperKit large-v3-turbo, and whisper.cpp large-v3-turbo.

- The model loads once and stays loaded. For FluidAudio and WhisperKit, a small Swift tool in `chunked/` loads the model and transcribes every chunk in one process, the way the app would. For whisper.cpp, `whisper-server` holds the model and each chunk goes to it with curl over localhost, which adds a few milliseconds per chunk.
- Each chunk is transcribed on its own, and the texts are joined. Nothing carries over between chunks.
- `fixed15` and `fixed30` cut every 15 or 30 seconds, wherever that falls, even mid-word.
- `vad` cuts at pauses of half a second or more found by the Silero voice activity detector (`whisper-vad-speech-segments` from Homebrew's whisper-cpp), which splits speech after 30 seconds. Silence between chunks is never sent. A piece shorter than a second joins the next one together with the pause between them, so such a chunk holds silence and can run past 30 seconds.
- `builtin` is FluidAudio's own streaming mode (`fluidaudiocli transcribe --streaming`): 11 second chunks with 2 seconds of context on each side and seam repair. It reports only total processing time, so its latency cells are empty. WhisperKit's CLI has `--stream-simulated`, but it plays the file back in real time and printed no text when its output went to a file, so it is not in the table.
- Latency plays the clip back at normal speed. A chunk is ready the moment it ends, the engine starts on it as soon as it is free, and the wait is the time from the chunk's end to its text. It is a best case: the engine has the machine to itself.
- One run per row, so treat a point or two as noise.

## Diarization

Diarization answers "who spoke when". A diarizer does not know names. It labels turns as speaker 1, speaker 2 and so on, and the scorer pairs those labels with the real speakers before counting errors.

### The diarizers

Each diarizer has a small script in `diarizers/`. They share one interface, like the speech-to-text runners, and write an RTTM file (the standard text format for speaker turns, one turn per line):

```bash
diarizers/<runner>.sh <setting> <input.wav> <output.rttm>
```

| Diarizer id | Runner | Runs on | What it does |
|---|---|---|---|
| sherpa-onnx-wespeaker | sherpa-onnx 2.0.1 (Python) | CPU (ONNX Runtime) | pyannote segmentation 3.0 finds speech turns, a WeSpeaker ResNet34 model turns each into a voice fingerprint, then clustering groups them into speakers |
| fluidaudio-offline | FluidAudio v0.18.3 CLI | Neural Engine (CoreML) | the same kind of pipeline, with VBx clustering over the whole file |
| fluidaudio-streaming | FluidAudio v0.18.3 CLI | Neural Engine (CoreML) | the same models on 10 second chunks, the way a live recorder sees audio |

sherpa-onnx downloads its two models from the k2-fsa GitHub releases into `.cache/models/sherpa-onnx` (about 33 MB). FluidAudio reuses the command line tool that the speech-to-text half builds. Its `process` command has no option for a model folder, so it saves the diarization models in `~/Library/Application Support/FluidAudio`. Delete that folder too if you want the space back.

Every diarizer runs with its default settings and is told nothing about how many people are in the room, because Recall will not know that either.

### How DER is scored

`score_der.py` uses `pyannote.metrics`, the scorer most diarization papers use. It needs no account. It reports DER and its three parts:

- **Miss.** Someone spoke, but the diarizer heard nobody.
- **False alarm.** The diarizer heard a speaker during silence.
- **Confusion.** The diarizer heard the speech but gave it to the wrong speaker.

The three add up to DER. We use a 0.25 second collar, the usual setting for AMI. The quarter second on each side of every reference boundary is not scored, because human annotators disagree there too. We print two versions. "With overlap" scores every second. "Without overlap" skips the seconds where two or more people talk at once. On this meeting, overlapped speech is where most misses come from, so the gap between the two numbers is large.

The reference turns come from the AMI segment annotations, one turn per stretch of speech per person. `run_diarization.sh` runs a 10 second warm-up first, then three timed runs and three runs on the 60 second clip with `measure.py`, the same way the speech-to-text half does.

### What we learned about the diarizers

- sherpa-onnx with the threshold from its own example (0.5) found 48 speakers in a meeting with four and scored 59.9%. That was a configuration problem, not a verdict on the library. `tune_sherpa.py` tried eight thresholds on the dev clip (AMI ES2002a, a different meeting) and picked 1.0, the lowest DER there. On the scored clip that threshold finds 5 speakers and scores 34.0%. The scored-clip columns below are for the record only. 1.1 would have been slightly better on the scored clip (32.4%), which is the kind of gap you accept when you do not tune on the test.
- Telling sherpa-onnx the real number of speakers (the "oracle" row) barely helps: 33.6% against 34.0%. Its remaining error is mostly missed speech in overlap, not clustering.
- The 60 second smoke clip is almost all one person. It proves the scripts run but says nothing about telling speakers apart. Use the 10 minute clip for that.
- Diarization runs on AMI only. The LibriSpeech clip has one reader at a time with silences we added between them, so there is no "who spoke when" to get wrong.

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

### Diarization results

Full run, 10 minute clip. Apple M5 Max, 64 GB, macOS 26.5.1. Started 2026-11-29T05:48:39+00:00, power: AC Power (battery 100%; finishing charge), Screenpipe not running. Note: Machine not idle: Docker Desktop (about 58% of one core), a virtual machine (about 20%) and Chrome were running, and a Swift build in another worktree may have been running. Screenpipe was not running; that was not caused by this benchmark, which never starts or stops it.

| Diarizer | Setting | Runs on | DER | Miss | False alarm | Confusion | DER without overlap | Speakers (found / real) | RTF | RTF without load | CPU avg % | CPU peak % | Peak RSS MB | Peak footprint MB |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| fluidaudio-offline | offline | Neural Engine (CoreML) | 26.9% | 22.9% | 0.9% | 3.1% | 13.9% | 4 / 4 | 0.003 | 0.002 | 124 | 201 | 268 | 862 |
| fluidaudio-streaming | streaming | Neural Engine (CoreML) | 34.4% | 25.6% | 1.1% | 7.7% | 20.8% | 5 / 4 | 0.005 | 0.004 | 55 | 63 | 323 | 463 |
| sherpa-onnx-wespeaker | threshold=1.0 | CPU (ONNX Runtime) | 34.0% | 19.5% | 1.1% | 13.4% | 21.8% | 5 / 4 | 0.099 | 0.096 | 99 | 104 | 331 | 302 |
| sherpa-onnx-wespeaker-oracle | speakers=4 | CPU (ONNX Runtime) | 33.6% | 19.5% | 1.1% | 13.0% | 21.5% | 4 / 4 | 0.099 | 0.094 | 99 | 104 | 331 | 302 |

All three runs of every diarizer wrote the same speaker turns. fluidaudio-offline's footprint (862 MB) is much higher than its RSS (268 MB), so it holds GPU memory too. The oracle row is told the real speaker count, which Recall will never know. It is a reference, not a comparable result.

Smoke run, 60 second clip, same machine, on battery, from the earlier version of the scripts (one run, no footprint):

| Diarizer | Setting | Runs on | DER | Miss | False alarm | Confusion | DER without overlap | Speakers (found / real) | RTF | CPU avg % | CPU peak % | Peak RSS MB |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| fluidaudio-offline | offline | Neural Engine (CoreML) | 2.4% | 1.7% | 0.7% | 0.0% | 2.4% | 1 / 2 | 0.007 | 0 | 0 | 193 |
| fluidaudio-streaming | streaming | Neural Engine (CoreML) | 4.1% | 2.4% | 1.7% | 0.0% | 4.1% | 1 / 2 | 0.011 | 34 | 68 | 141 |
| sherpa-onnx-wespeaker | wespeaker_en_voxceleb_resnet34_LM.onnx | CPU (ONNX Runtime) | 3.5% | 1.7% | 1.8% | 0.0% | 3.5% | 1 / 2 | 0.120 | 97 | 102 | 219 |

The second speaker talks for a quarter of a second, so every diarizer found one speaker and still scored well. fluidaudio-offline finished in under half a second, too fast for the five-per-second CPU sampler to catch, so its CPU shows 0.

## Which engine for which Mac

These picks rest on the chunked (live-like) numbers, because that is how Recall will run: model loaded once, audio arriving a piece at a time. The whole-file numbers back them up. Everything comes from one machine, one meeting and one audiobook clip. Recall is a Swift app, so an engine that ships as a Swift package with CoreML models embeds without a Python runtime. FluidAudio and WhisperKit do. parakeet-mlx needs Python. whisper.cpp is C++ and needs a bridge.

The chunk size matters as much as the engine. 30 second chunks matched or beat 15 second chunks for every engine on both clips (the one tie is Parakeet v2 on LibriSpeech, 3.6% against 3.5%). 15 second chunks lost up to 15 points and sometimes came back empty. Cutting at pauses helped on clean speech and cost 5 to 13 points on the meeting, where the detector threw away quiet speech. So both picks assume fixed 30 second chunks. A pause-based cut could come back later if the detector is tuned to keep quiet speech, which this benchmark did not try.

### Heavy tier, 64 GB M5 Max (measured)

- **Speech to text: FluidAudio with Parakeet v2, 30 second chunks.** Best live-like WER on the meeting (17.8%), 3.6% on clean speech, median wait 0.18 s (0.32 s at the 95th percentile), RTF 0.006 and 152 MB of footprint. WhisperKit large-v3-turbo is better on clean speech (1.8% against 3.6%, about 26 words in 1,473) but worse on the meeting (21.0%) and makes you wait 1.3 s on median and 3.2 s at the 95th percentile. whisper.cpp large-v3-turbo sits between them (20.9% and 2.4%, 0.31 s) but needs a C++ bridge and 2.2 GB.
- **If Recall must handle languages other than English:** WhisperKit large-v3-turbo, 30 second chunks, rather than Parakeet v3. I changed this from the first version of this section, which picked v3 from whole-file numbers. In the live-like test v3 was worse than v2 everywhere, returned empty text for 4 of 40 clean-speech chunks at 15 seconds, and dropped 10.7% of clean speech in FluidAudio's own streaming mode. WhisperKit is Swift, covers 99 languages, and 3 seconds of worst-case wait is fine for notes that appear as you talk.
- **Diarization: FluidAudio offline.** DER 26.9% (13.9% without overlap), the right number of speakers, RTF 0.003. Recall can run it over each finished stretch of audio, say every few minutes, and relabel. A 10 minute stretch takes 1.5 seconds here. The streaming mode is the option for live labels while someone talks, at 7.5 points more DER and one extra speaker. sherpa-onnx, tuned on a different meeting, lands at 34.0%, about level with FluidAudio streaming, but runs on one CPU core at RTF 0.099 and needs Python or C++.

### Light tier, 8 GB M2 Air (estimate, not measured)

Nothing ran on an M2 Air. These picks are estimates built on three things:

1. The footprint measured here. A model needs the same memory on any Mac. CoreML engines may hold some Neural Engine memory outside the footprint, so leave margin.
2. The speed measured here, times an assumed slowdown of 10 for an M2 Air against this M5 Max. The assumption comes from core counts and is deliberately pessimistic. This Mac has 18 CPU cores and 40 GPU cores (`sysctl`, `system_profiler`). Apple lists M2 with an 8-core CPU, up to 10 GPU cores and a 15.8 trillion operations per second Neural Engine ([Apple, June 2022](https://www.apple.com/newsroom/2022/06/apple-unveils-m2-with-breakthrough-performance-and-capabilities/)). Four times fewer GPU cores, older cores, and a fanless case that slows down under long load make 10 a safe guess. I could not get Geekbench numbers to check it (browser.geekbench.com refused the request), and I found no Apple figure for the M5 Max Neural Engine. Treat the factor as an assumption until someone runs `./run_all.sh` on an Air.
3. Real time means the engine finishes each chunk before the next one arrives. With the factor of 10, Parakeet v2 on 30 second chunks would wait about 1.8 s on median and 3.2 s at the 95th percentile, and use about 6% of real time. WhisperKit large-v3-turbo would wait about 13 s on median and 32 s at the 95th percentile, more than a whole chunk, so it would fall behind.

- **Speech to text: FluidAudio with Parakeet v2, 30 second chunks.** Same accuracy as on the heavy tier, 152 MB of footprint, and the only strong engine that stays comfortably live under the slowdown assumption. It also used a third of v3's CPU in the whole-file runs (85% against 243%), which matters on 8 cores that also capture the screen. English only. There is no good multilingual pick for this tier from these numbers: WhisperKit turbo would fall behind, and v3 failed in the ways described above. parakeet-mlx is out: 6.4 GB of footprint on an 8 GB Mac.
- **Diarization: FluidAudio offline**, run over finished stretches as on the heavy tier. Estimated RTF about 0.03 and 862 MB of footprint while it runs. If that is too much next to everything else on an 8 GB Mac, the streaming mode needs 463 MB and costs 7.5 points of DER.

### What would change the picks

- Measuring on an Air. If the real slowdown is far worse than 10, or the Neural Engine memory that footprint misses is large, the light tier may need smaller models or longer chunks.
- A voice activity detector tuned to keep quiet speech. If pause-based chunks stop losing words on meetings, they give lower latency and skip silence, which saves power on an always-on recorder.
- Carrying context between chunks. Every chunk here starts from nothing. Overlapping chunks or a text prompt from the previous chunk could close the gap to whole-file accuracy, and might help v3 and WhisperKit more than v2.
- More meetings. One 10 minute AMI clip cannot rank engines that are a point or two apart.
- A clean run with nothing else using the Mac. This run had Docker Desktop, a virtual machine and Chrome going, and maybe a Swift build.

### Licenses

Checked on the Hugging Face model cards and GitHub license fields on 2026-11-28.

| Part | Used by | License | Source |
|---|---|---|---|
| Parakeet TDT 0.6b v2 and v3 (NVIDIA) | FluidAudio, parakeet-mlx | CC-BY-4.0 | [v2](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2), [v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) |
| Parakeet CoreML conversions | FluidAudio | CC-BY-4.0 | [v2](https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v2-coreml), [v3](https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml) |
| Parakeet MLX conversion | parakeet-mlx | CC-BY-4.0 | [mlx-community](https://huggingface.co/mlx-community/parakeet-tdt-0.6b-v2) |
| FluidAudio | library | Apache-2.0 | [GitHub](https://github.com/FluidInference/FluidAudio) |
| parakeet-mlx, MLX | library | Apache-2.0, MIT | [parakeet-mlx](https://github.com/senstella/parakeet-mlx), [MLX](https://github.com/ml-explore/mlx) |
| Whisper code and weights (OpenAI) | all Whisper rows | MIT | [GitHub](https://github.com/openai/whisper), [large-v3-turbo card](https://huggingface.co/openai/whisper-large-v3-turbo). The base.en card on Hugging Face says Apache-2.0, which does not match the MIT repo. |
| whisper.cpp and its ggml models | library | MIT | [GitHub](https://github.com/ggml-org/whisper.cpp), [models](https://huggingface.co/ggerganov/whisper.cpp) |
| WhisperKit and its CoreML models | library | MIT | [GitHub](https://github.com/argmaxinc/WhisperKit), [models](https://huggingface.co/argmaxinc/whisperkit-coreml) |
| Silero VAD (ggml build) | whisper.cpp experiment only | MIT | [ggml-org/whisper-vad](https://huggingface.co/ggml-org/whisper-vad), [Silero](https://github.com/snakers4/silero-vad) |
| sherpa-onnx | library | Apache-2.0 | [GitHub](https://github.com/k2-fsa/sherpa-onnx) |
| pyannote segmentation 3.0, as redistributed by k2-fsa | sherpa-onnx | MIT (CNRS) | LICENSE file inside the [k2-fsa release tarball](https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-segmentation-models/sherpa-onnx-pyannote-segmentation-3-0.tar.bz2); upstream [pyannote/segmentation-3.0](https://huggingface.co/pyannote/segmentation-3.0) is MIT but needs a Hugging Face login, the k2-fsa copy does not |
| WeSpeaker ResNet34-LM | sherpa-onnx, FluidAudio streaming | CC-BY-4.0 | [Wespeaker](https://huggingface.co/Wespeaker/wespeaker-voxceleb-resnet34-LM) |
| FluidAudio offline diarization models (pyannote Community-1, BUT PLDA) | FluidAudio offline | CC-BY-4.0, scoped to named files | [NOTICE.md](https://huggingface.co/FluidInference/speaker-diarization-coreml/blob/main/NOTICE.md) |
| FluidAudio streaming diarization models | FluidAudio streaming | MIT (segmentation), CC-BY-4.0 (embeddings) | same NOTICE.md, "Legacy artifacts" |

Everything the picks use allows commercial use. CC-BY-4.0 needs attribution, so Recall's about screen must credit NVIDIA for Parakeet, and pyannote, WeSpeaker, BUT Speech@FIT and Fluid Inference for the diarization models.

## Engines we left out

- **Moonshine.** Its models are built for short segments, so a 10 minute file needs a separate voice activity detection and chunking step. That is more code than the other engines need, and Parakeet through FluidAudio already covers the small-memory case.
- **Distil-Whisper.** WhisperKit publishes a distil-large-v3 turbo model. It is a large model, so it would not help the light tier, and large-v3-turbo already covers the heavy tier.

## Notes from the scripts

- The chunked Swift tool pins FluidAudio v0.18.3 and WhisperKit v1.1.1, the version behind Homebrew's whisperkit-cli. A chunk an engine fails on counts as no text, and the reason is printed, so a run full of errors does not pass for a run full of silence.
- Network and launcher time stay out of the timings. parakeet-mlx runs with Hugging Face offline after the first download and is called from `.venv` directly, not through `uv run`. WhisperKit gets the model folder on disk, or its CLI checks Hugging Face on every run.
- `--skip-special-tokens` keeps WhisperKit's timestamp tokens out of the text. whisper.cpp's `-otxt` writes plain text even with timestamps on.
- The k2-fsa release tag really is spelled `speaker-recongition-models` upstream. Do not fix it.
- `measure.py` drops its first sample, which is always 0.
- The AMI windows start at 2:00, because the first two minutes are mostly people settling in. The 10 s clip is only for the warm-up run.
- `prepare_data.py` sorts reference words by start time with a stable sort, so words that start together keep speaker order. Downloads retry on every curl error, resume with `--continue-at -`, and are renamed into place only when complete.
- `score_der.py` scores from the clip start to the last turn in either file and says so, so pyannote does not guess the region or warn.
- `run_all.sh` keeps going if one half fails, so the other table is still written. Smoke mode runs every diarizer, since all are small. parakeet-mlx is in its own uv group so the scoring tools stay small, but `run_asr.sh` installs it by default.

## Synthetic speech for recording checks

This optional developer tool sends fixed synthetic phrases to ElevenLabs. Generation consumes account credits. It reads no recordings or transcripts. Recall itself does not use the SDK.

From `bench`, set `ELEVENLABS_API_KEY` in your environment and replace `VOICE_ID` with a voice available to your account. Omit `--generate` to print the cache directory without contacting the service.

~~~sh
uv run --frozen --only-group voice-fixtures python voice_fixtures.py --voice-id VOICE_ID --generate
~~~

The tool caches five short clips and a meeting passage under `data/voice-fixtures` by voice, model and script. Reruns request only missing clips. It loops the passage into a ten-minute, 16 kHz track for measuring recording gaps. Use the original datasets for recognition accuracy.

Run the offline tests with `python3 -m unittest test_voice_fixtures`. They use a mock client and require no API key or SDK.

## Replay the microphone gate offline

From the repository root, run `swift test --filter micGateBoundariesWithSyntheticNoise` for deterministic silence, quiet, spike, steady energy, sudden onset and four versus five speech frames. The same steady noise can trigger the gate after silence while staying below the adaptive threshold when present from startup.

For the optional speech sweep, use the existing synthetic cache described above. The generator without `--generate` prints its directory relative to `bench`. Generating missing audio separately requires service access and may incur charges. Keep generated speech out of version control.

Set `VOICES` to the cache directory and `RUN` to a private, writable directory outside the checkout. Use canonical paths without symlinks. The replay accepts only the generator's mono 16 kHz PCM16 WAV layout, from 0.5 to 20 seconds per clip.

~~~sh
(
    set -eu
    umask 077
    clips=$(mktemp -d "${RUN:?}/mic.XXXXXXXX")
    trap 'rm -f "$clips/control.wav" "$clips/included.wav" "$clips/allowed.wav"; rmdir "$clips"' EXIT
    for name in control included allowed; do
        cp "${VOICES:?}/$name.wav" "$clips/$name.wav"
    done
    RECALL_MIC_FIXTURE_DIR="$clips" swift test --filter micThresholdFixtureReplay
)
~~~

Indices 0, 1 and 2 correspond to control, included and allowed. For repeat comparisons, privately compare SHA-256 checksums of the same three cached files in that order. Silence and all full-level clips must pass before interpreting attenuation. Preserved duration measures the portion of each input clip retained with identical sample values, including pauses and excluding added padding. The test measures chunking only, without playback, microphone access or transcription.

## Compare music and speech offline

Use Python 3.11 or later with NumPy and SciPy from the locked bench environment. Set `VOICES` to an existing synthetic fixture directory with `control.wav`, `included.wav`, and `meeting.wav` from `voice_fixtures.py`. Set `RUN` to a new private directory outside the checkout. Use a prebuilt FluidAudio 0.18.3 CLI and a complete local v2 model directory. Run from the repository root. Keep network access disabled. These commands never start Recall, record, play sound, or call the speech generation service.

```sh
umask 077
python -I -B bench/test_audio_mixtures.py
python -I -B bench/audio_mixtures.py generate "$VOICES" "$RUN"
python -I -B bench/audio_mixtures.py transcribe "$RUN" "$CLI" "$MODEL" v2 --limit 1
python -I -B bench/audio_mixtures.py transcribe "$RUN" "$CLI" "$MODEL" v2
python -I -B bench/audio_mixtures.py score "$RUN" > "$RUN/report.json"
```

To reproduce the first three variants with their original timings and append the multipath rows, add `--extend-from "$PREVIOUS_RUN"` to generation. This checks the previous matrix against fresh PCM digests and keeps the old rows in their original order. It does not copy transcripts.

Run one command at a time per directory. Each transcription call resumes with the next distinct PCM digest. Use a fresh directory after changing the model, fixture text, or CLI. Scoring requires every transcript. The report omits transcript text. Keep the entire directory private.

The clean microphone control and ambient cases have no playback reference. Speaker cases add delayed playback and a weaker reflection to the microphone. The direct track contains just the playback. The echo candidate estimates a single delay and gain from the two signals. The multipath candidate picks up to six correlated delays, refits their gains together, and stops when the remaining signal has weak correlation with playback. It leaves residual audio intact to protect quiet local speech. Both echo candidates pass direct and missing-reference audio through. The enhancement candidate reduces persistent spectral energy on each track independently. All candidates use the full clip. None sees the case labels or expected words.

The lyrics proxy uses synthetic spoken words over an instrumental. It cannot establish performance on singing. The podcast uses a synthetic monologue. Overlap uses two different phrases from one synthetic voice. These cases do not model real room acoustics, distinct speakers, or capture policy.

- For each channel, divide `retained_words` by `wanted_words` when the denominator is positive. The scorer counts the longest ordered match of normalized words, including repeats. Only local speech is wanted on the microphone. Direct audio targets remote speech in calls, overlap and podcasts.
- `false_words` counts every remaining output word, including substitutions. Background music and the spoken lyrics proxy have no target words. Local speech over either still counts as wanted on the microphone.
- `duplicate_hits` counts distinct adjacent word pairs present in both transcripts of the same case and variant. It appears on paired microphone rows. Common phrases can coincide by chance. This estimates search overlap before indexing.
- `filter_wall_ms` and `filter_cpu_ms` cover signal processing. `asr_wall_ms` and `asr_cpu_ms` cover a separate CLI process including startup and model loading. CPU measures process time, excluding accelerator work. Identical clips share one ASR measurement. Treat single runs as diagnostic. They cannot establish live latency, power use, or a production default.

See the [synthetic comparison](audio-mixtures.md) for measured results and limits.
