# Speech-to-text benchmark

Recall will transcribe audio on the Mac itself. Before we pick an engine, we want real numbers from our own machines, not from blog posts. These scripts run several open-source speech-to-text engines on the same 10 minute meeting recording and measure four things for each one:

- **WER** (word error rate). The share of words the engine got wrong. Lower is better.
- **RTF** (real-time factor). Processing time divided by audio length. 0.05 means 10 minutes of audio took 30 seconds.
- **CPU**, average and peak, as a percentage where 100 means one core fully busy.
- **Peak RAM**, measured as resident memory (RSS) of the engine's processes.

This folder covers transcription. The diarization half (who spoke when) uses the same data and the reference `.rttm` files that `prepare_data.py` already writes.

## What you need

- A Mac with Apple Silicon and Xcode installed (FluidAudio is built from source with `swift build`).
- [Homebrew](https://brew.sh), then:

  ```bash
  brew install uv ffmpeg whisper-cpp whisperkit-cli
  ```

Nothing needs an account or an API key. Every model downloads from a public Hugging Face repo.

## Run it

```bash
cd bench
./run_asr.sh --smoke   # quick check, about a minute after the first download
./run_asr.sh           # the real benchmark on the 10 minute clip
```

Other options:

```bash
./run_asr.sh --list                                      # print engine ids
./run_asr.sh --engines whispercpp-base.en,fluidaudio-parakeet-v3
```

Results land in `results/asr.json` (every number) and `results/asr.md` (a table you can paste). Both files are git-ignored because they belong to one machine. Copy the table into this README when you want to keep it.

The first run downloads about 7 GB in total (the heavy models are about 1.6 GB each) and builds FluidAudio for a few minutes. `--smoke` skips the two large-v3-turbo models and downloads about 4 GB. Everything goes into `bench/.cache`, which git ignores. Delete that folder to get the disk space back.

## What each step does

`run_asr.sh` does these steps in order. You can run each one by hand.

1. **Install Python packages.** `uv sync --all-groups` reads `pyproject.toml` and `uv.lock`, which pin exact versions, and installs them into `bench/.venv`.
2. **Prepare the data.** `uv run python prepare_data.py` downloads the meeting audio and the annotation zip, then writes three clips into `.cache/clips/`. Each clip has a `.wav` (16 kHz mono), a `.txt` reference transcript and a `.rttm` file with speaker turns.
3. **Warm up each engine.** Each engine runs once on a 10 second clip, untimed. This downloads the model, builds FluidAudio if needed, and lets macOS compile CoreML models for the Neural Engine. Without it the first engine would look slow for reasons that have nothing to do with transcription.
4. **Timed run.** `measure.py` starts the engine on the test clip and samples the whole process tree five times a second with psutil. It records wall time, average and peak CPU, and peak RSS into `timing.json`.
5. **Score.** `score_wer.py` compares the engine's text with the reference and writes `wer.json`.
6. **Summarize.** `summarize.py` gathers every engine into `results/asr.json` and `results/asr.md`.

Per-engine files stay in `results/asr/<engine id>/` so you can read what each engine heard (`hypothesis.txt`).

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

Every engine runs with its own default settings, in English, with no prompt. whisper.cpp uses its default of 4 CPU threads alongside the GPU.

## How to read the numbers

**WER uses a normalizer.** Before scoring, both texts go through the English text normalizer from OpenAI's Whisper project (the `whisper-normalizer` package). It lowercases, strips punctuation, writes numbers one way, and drops fillers like "um" and "uh". This is the usual way to compare Whisper-style engines. Without it, "Okay." against "okay" would count as an error.

**The reference is what people said, including false starts.** It comes from the AMI word-level annotations. We keep every `<w>` word and drop punctuation tokens and non-speech events such as laughter, coughs and pauses. Words cut off mid-way (marked `trunc` in AMI) stay in, so engines that skip them lose a little.

**RSS is a lower bound for GPU and Neural Engine engines.** Model weights that live in Metal buffers or in the Neural Engine's memory are not always counted in a process's RSS. So a CoreML engine showing 200 MB may really use more. Compare engines on the same backend with confidence. Compare across backends with care, and check Activity Monitor's "Memory" column if it matters.

**Wall time includes loading the model.** Recall loads a model once and keeps it, so for long recordings the real speed is a bit better than the RTF here. On the 60 second smoke clip, loading dominates and RTF says little.

**Other apps skew CPU numbers.** Anything else running, Screenpipe in particular, adds load and can slow engines down. Close other recorders before a run you plan to keep, or say in the table that they were running.

## Dataset and license

The audio and transcripts come from the [AMI Meeting Corpus](https://groups.inf.ed.ac.uk/ami/corpus/), meeting ES2004a, headset mix, with the manual annotations release 1.6.2. AMI is licensed under [Creative Commons Attribution 4.0](https://creativecommons.org/licenses/by/4.0/). Credit goes to the AMI Consortium. The reference paper is:

> Jean Carletta et al. "The AMI Meeting Corpus: A Pre-Announcement." Machine Learning for Multimodal Interaction, 2005.

We use a fixed window from 2:00 to 12:00 (600 seconds, 1,311 reference words, four speakers). The smoke clip is 2:00 to 3:00. We never commit the audio. `prepare_data.py` downloads it each time from the AMI site.

The AMI server sometimes answers "403 Forbidden" for a few seconds at a time. `prepare_data.py` retries, so a run may pause there briefly.

## Results

### Smoke run, 60 second clip

Apple M5 Max, 64 GB, macOS 26.5.1, on battery, with Screenpipe running in the background. This run proves each script works end to end. With only 148 reference words, one wrong word moves WER by about 0.7 points, so do not rank engines from it.

| Engine | Model | Tier | Runs on | WER | Sub | Del | Ins | RTF | CPU avg % | CPU peak % | Peak RSS MB |
|---|---|---|---|---|---|---|---|---|---|---|---|
| fluidaudio-parakeet-v2 | v2 | light | Neural Engine (CoreML) | 3.9% | 3 | 3 | 0 | 0.011 | 51 | 102 | 114 |
| fluidaudio-parakeet-v3 | v3 | light | Neural Engine (CoreML) | 3.9% | 3 | 2 | 1 | 0.011 | 149 | 298 | 216 |
| parakeet-mlx-tdt-0.6b-v2 | mlx-community/parakeet-tdt-0.6b-v2 | heavy | GPU (MLX) | 4.6% | 4 | 3 | 0 | 0.029 | 96 | 152 | 1449 |
| whispercpp-base.en | base.en | light | GPU (Metal) | 8.5% | 5 | 8 | 0 | 0.022 | 57 | 125 | 390 |
| whispercpp-small.en | small.en | light | GPU (Metal) | 6.5% | 3 | 6 | 1 | 0.029 | 60 | 99 | 888 |
| whisperkit-base.en | base.en | light | Neural Engine (CoreML) | 11.1% | 6 | 10 | 1 | 0.018 | 109 | 189 | 213 |

### Full run, 10 minute clip

Not run yet. It needs the laptop on power. Run `./run_asr.sh` from this folder and paste `results/asr.md` here.

## Engines we left out

- **Moonshine.** Its models are built for short segments, so a 10 minute file needs a separate voice activity detection and chunking step. That is more code than the other engines need, and Parakeet through FluidAudio already covers the small-memory case.
- **Distil-Whisper.** WhisperKit publishes a distil-large-v3 turbo model. It is a large model, so it would not help the light tier, and large-v3-turbo already covers the heavy tier.
