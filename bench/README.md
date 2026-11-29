# Speech-to-text and diarization benchmark

Recall will transcribe audio on the Mac itself and work out who spoke when. Before we pick engines, we want real numbers from our own machines, not from blog posts. These scripts run several open-source engines on the same 10 minute meeting recording.

The speech-to-text half measures four things for each engine:

- **WER** (word error rate). The share of words the engine got wrong. Lower is better.
- **RTF** (real-time factor). Processing time divided by audio length. 0.05 means 10 minutes of audio took 30 seconds.
- **CPU**, average and peak, as a percentage where 100 means one core fully busy.
- **Peak RAM**, measured as resident memory (RSS) of the engine's processes.

The diarization half (who spoke when) measures **DER** (diarization error rate, the share of speech time labelled wrong) plus the same speed, CPU and RAM numbers. It uses the reference `.rttm` speaker turns that `prepare_data.py` writes. See [Diarization](#diarization) below.

## What you need

- A Mac with Apple Silicon and Xcode installed (FluidAudio is built from source with `swift build`).
- [Homebrew](https://brew.sh), then:

  ```bash
  brew install uv ffmpeg whisper-cpp whisperkit-cli
  ```

Nothing needs an account or an API key. Every model downloads from a public Hugging Face repo or a GitHub release.

## Run it

```bash
cd bench
./run_all.sh --smoke   # quick check of both halves on the 60 second clip
./run_all.sh           # the real benchmark on the 10 minute clip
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

Results land in `results/asr.json` and `results/diarization.json` (every number) and in `results/asr.md` and `results/diarization.md` (tables you can paste). Both files are git-ignored because they belong to one machine. Copy the table into this README when you want to keep it.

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

Apple M5 Max, 64 GB, macOS 26.5.1, on power, with Screenpipe running in the background, so CPU numbers run high. 1,311 reference words.

| Engine | Model | Tier | Runs on | WER | Sub | Del | Ins | RTF | CPU avg % | CPU peak % | Peak RSS MB |
|---|---|---|---|---|---|---|---|---|---|---|---|
| fluidaudio-parakeet-v2 | v2 | light | Neural Engine (CoreML) | 16.4% | 38 | 176 | 4 | 0.006 | 85 | 116 | 211 |
| fluidaudio-parakeet-v3 | v3 | light | Neural Engine (CoreML) | 16.7% | 46 | 172 | 4 | 0.006 | 227 | 374 | 255 |
| parakeet-mlx-tdt-0.6b-v2 | mlx-community/parakeet-tdt-0.6b-v2 | heavy | GPU (MLX) | 20.3% | 50 | 217 | 3 | 0.007 | 56 | 170 | 924 |
| whispercpp-base.en | base.en | light | GPU (Metal) | 27.6% | 75 | 283 | 10 | 0.006 | 96 | 159 | 472 |
| whispercpp-large-v3-turbo | large-v3-turbo | heavy | GPU (Metal) | 73.4% | 232 | 737 | 10 | 0.015 | 49 | 267 | 2100 |
| whispercpp-small.en | small.en | light | GPU (Metal) | 27.3% | 35 | 324 | 5 | 0.010 | 75 | 268 | 970 |
| whisperkit-base.en | base.en | light | Neural Engine (CoreML) | 26.6% | 67 | 280 | 7 | 0.006 | 129 | 208 | 378 |
| whisperkit-large-v3-turbo | large-v3-v20240930_turbo | heavy | Neural Engine (CoreML) | 21.0% | 31 | 242 | 7 | 0.026 | 52 | 117 | 664 |

What stands out:

- Parakeet through FluidAudio is the most accurate here and also among the fastest, at about 210 to 255 MB of RSS. That makes it the strongest light-tier pick on this clip.
- whisper.cpp large-v3-turbo fell into a loop and wrote "I'm thinking on my feet" over and over for the second half of the clip. It produced 542 words against 1,311 in the reference. This is a known Whisper failure on long audio, not a scoring bug. The same model through WhisperKit did not loop.
- Every engine has far more deletions than substitutions. The meeting has four people who talk over each other and say short things like "yeah" and "mm-hmm", and the reference keeps every one of those words. All engines drop many of them, so WER here is higher than the 4 to 11% on the 60 second clip, where one person talks most of the time.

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

The reference turns come from the AMI segment annotations, one turn per stretch of speech per person. `run_diarization.sh` runs a 10 second warm-up first, then times the run with `measure.py`, the same way the speech-to-text half does.

### What we learned about the diarizers

- sherpa-onnx with the threshold from its own example found 48 speakers in a meeting with four. Nearly all of its error is confusion. A higher clustering threshold would give fewer speakers, but tuning it on the same clip we score would flatter it, so the table shows the default.
- The 60 second smoke clip is almost all one person. It proves the scripts run but says nothing about telling speakers apart. Use the 10 minute clip for that.

### Diarization results

Full run, 10 minute clip. Apple M5 Max, 64 GB, macOS 26.5.1, on power, with Screenpipe running in the background.

| Diarizer | Setting | Runs on | DER | Miss | False alarm | Confusion | DER without overlap | Speakers (found / real) | RTF | CPU avg % | CPU peak % | Peak RSS MB |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| fluidaudio-offline | offline | Neural Engine (CoreML) | 26.9% | 22.9% | 0.9% | 3.1% | 13.9% | 4 / 4 | 0.003 | 116 | 184 | 267 |
| fluidaudio-streaming | streaming | Neural Engine (CoreML) | 34.4% | 25.6% | 1.1% | 7.7% | 20.8% | 5 / 4 | 0.005 | 55 | 64 | 323 |
| sherpa-onnx-wespeaker | wespeaker_en_voxceleb_resnet34_LM.onnx | CPU (ONNX Runtime) | 59.9% | 19.6% | 1.5% | 38.8% | 46.7% | 48 / 4 | 0.098 | 99 | 104 | 326 |

Smoke run, 60 second clip, same machine, on battery:

| Diarizer | Setting | Runs on | DER | Miss | False alarm | Confusion | DER without overlap | Speakers (found / real) | RTF | CPU avg % | CPU peak % | Peak RSS MB |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| fluidaudio-offline | offline | Neural Engine (CoreML) | 2.4% | 1.7% | 0.7% | 0.0% | 2.4% | 1 / 2 | 0.007 | 0 | 0 | 193 |
| fluidaudio-streaming | streaming | Neural Engine (CoreML) | 4.1% | 2.4% | 1.7% | 0.0% | 4.1% | 1 / 2 | 0.011 | 34 | 68 | 141 |
| sherpa-onnx-wespeaker | wespeaker_en_voxceleb_resnet34_LM.onnx | CPU (ONNX Runtime) | 3.5% | 1.7% | 1.8% | 0.0% | 3.5% | 1 / 2 | 0.120 | 97 | 102 | 219 |

The second speaker talks for a quarter of a second, so every diarizer found one speaker and still scored well. fluidaudio-offline finished in under half a second, too fast for the five-per-second CPU sampler to catch, so its CPU shows 0.

## Engines we left out

- **Moonshine.** Its models are built for short segments, so a 10 minute file needs a separate voice activity detection and chunking step. That is more code than the other engines need, and Parakeet through FluidAudio already covers the small-memory case.
- **Distil-Whisper.** WhisperKit publishes a distil-large-v3 turbo model. It is a large model, so it would not help the light tier, and large-v3-turbo already covers the heavy tier.
