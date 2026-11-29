# Speech-to-text and diarization benchmark

Recall will transcribe audio on the Mac itself and work out who spoke when. Before we pick engines, we want real numbers from our own machines, not from blog posts. These scripts run several open-source engines on the same 10 minute meeting recording.

The speech-to-text half measures four things for each engine:

- **WER** (word error rate). The share of words the engine got wrong. Lower is better. Next to it, the table splits WER into words said while nobody else was talking and words said over someone else. See [Why every engine drops so many words](#why-every-engine-drops-so-many-words).
- **RTF** (real-time factor). Processing time divided by audio length. 0.05 means 10 minutes of audio took 30 seconds.
- **CPU**, average and peak, as a percentage where 100 means one core fully busy.
- **Peak RAM**, twice: resident memory (RSS) and physical footprint, the number Activity Monitor shows. Footprint also counts GPU memory, which RSS misses.

Each engine gets three timed runs. Speed, CPU and memory are the median of the three. WER comes from the first run, and the table says if a later run wrote different text.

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

Results land in `results/asr.json` and `results/diarization.json` (every number) and in `results/asr.md` and `results/diarization.md` (tables you can paste). These small files are committed, so the repo keeps the last full run. The per-engine folders under them (hypotheses and per-run timing) are git-ignored.

Each run starts by recording the power source and battery line from `pmset -g batt`, the UTC time, and whether Screenpipe is running. Those go into the JSON and the first line of every table. Add your own note with `BENCH_NOTE`, for example `BENCH_NOTE="Xcode was building" ./run_all.sh`.

The first run downloads about 7 GB in total (the heavy models are about 1.6 GB each) and builds FluidAudio for a few minutes. `--smoke` skips the two large-v3-turbo models and downloads about 4 GB. Everything goes into `bench/.cache`, which git ignores. Delete that folder to get the disk space back.

## What each step does

`run_asr.sh` does these steps in order. You can run each one by hand.

1. **Install Python packages.** `uv sync --all-groups` reads `pyproject.toml` and `uv.lock`, which pin exact versions, and installs them into `bench/.venv`.
2. **Prepare the data.** `uv run python prepare_data.py` downloads the meeting audio and the annotation zip, then writes three clips into `.cache/clips/`. Each clip has a `.wav` (16 kHz mono), a `.txt` reference transcript and a `.rttm` file with speaker turns.
3. **Record conditions.** `conditions.py` saves the power source, battery state, time and whether Screenpipe runs.
4. **Warm up each engine.** Each engine runs once on a 10 second clip, untimed. This downloads the model, builds FluidAudio if needed, and lets macOS compile CoreML models for the Neural Engine. Without it the first engine would look slow for reasons that have nothing to do with transcription.
5. **Timed runs.** `measure.py` starts the engine on the test clip and samples the whole process tree five times a second. It records wall time, average and peak CPU, peak RSS and peak physical footprint into `timing-1.json`. This happens three times. In the full run, the engine then runs three more times on the 60 second clip, for the load-free speed estimate below.
6. **Score.** `score_wer.py` compares the first run's text with the reference and writes `wer.json`.
7. **Summarize.** `summarize.py` gathers every engine into `results/asr.json` and `results/asr.md`.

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

Every engine runs in English with no prompt. Every engine except whisper.cpp uses its own default settings. whisper.cpp uses its default of 4 CPU threads alongside the GPU and one changed setting, `--max-context 0`, for all three of its models. The next section says why.

### whisper.cpp settings

With default settings, whisper.cpp large-v3-turbo scored 73.4% WER on the 10 minute clip. Its text explains why. After about five minutes it wrote "I'm thinking on my feet" 21 times and "I'm going to ask you to go first" 11 times, and nothing else. That is a broken run, not a result.

whisper.cpp cuts audio into 30 second windows and, by default, passes the text it already wrote into the next window as a prompt. Once one window goes wrong, the prompt carries the mistake forward, and the model keeps repeating it. `--max-context 0` turns the prompt off. A recorder that runs all day should use it anyway. One bad window in the morning should not spoil the afternoon.

I also tried the other usual fixes, each on all three models, on the 10 minute clip (whisper.cpp 1.8.4 from Homebrew, single runs):

| Settings | large-v3-turbo | small.en | base.en |
|---|---|---|---|
| defaults | 73.4% | 27.3% | 27.6% |
| `--max-context 0` | 28.8% | 27.5% | 29.3% |
| `--max-context 0 -sns` (suppress non-speech tokens) | 28.7% | 32.8% | 28.7% |
| `--max-context 0 --vad` (Silero VAD v5.1.2) | 28.6% | 33.4% | 39.5% |
| `--max-context 0 --vad -sns` | 28.2% | 35.2% | 40.1% |
| `--vad` alone | 70.7% | | |

The built-in VAD (voice activity detection, which skips silence) did not stop the loop by itself and made the two English-only models much worse, mostly through more deletions. `-sns` helped one model and hurt another. So the table uses `--max-context 0` and keeps every other whisper.cpp default: the entropy threshold of 2.4, the log-probability threshold of -1, and temperature fallback switched on. No row in the results uses VAD.

One caveat. I picked this setting after seeing these numbers on the same clip we score. It is the one standard fix with a clear reason behind it, not a tuned value, but it is still a choice made on the test data. WhisperKit runs the same large-v3-turbo weights with its own defaults and did not loop.

## How to read the numbers

**WER uses a normalizer.** Before scoring, both texts go through the English text normalizer from OpenAI's Whisper project (the `whisper-normalizer` package). It lowercases, strips punctuation, writes numbers one way, and drops fillers like "um" and "uh". This is the usual way to compare Whisper-style engines. Without it, "Okay." against "okay" would count as an error.

**The reference is what people said, including false starts.** It comes from the AMI word-level annotations. We keep every `<w>` word and drop punctuation tokens and non-speech events such as laughter, coughs and pauses. Words cut off mid-way (marked `trunc` in AMI) stay in, so engines that skip them lose a little.

**RSS is a lower bound for GPU and Neural Engine engines.** Model weights that live in Metal buffers or in the Neural Engine's memory are not always counted in a process's RSS. Use the footprint column instead when comparing across backends.

**RTF includes loading the model.** Recall loads a model once and keeps it, so the real speed is a bit better than RTF says. "RTF without load" estimates that speed. In the full run each engine also runs on the 60 second clip, which is the first minute of the 10 minute clip. Loading takes about the same time for both, so (10 minute time minus 60 second time) divided by 540 seconds is the speed on audio alone. It is an estimate and can come out a little off when the two times are close. On the smoke run, which only has the 60 second clip, the column stays empty.

**Peak footprint is the better memory number.** `measure.py` reads each process's lifetime peak "physical footprint" from macOS (`proc_pid_rusage`, no sudo) and adds them up for the process tree. This is the figure Activity Monitor shows in its Memory column, and it matches `/usr/bin/time -l`'s "peak memory footprint" (6,371 MB against 6,356 MB for parakeet-mlx). It counts memory the GPU uses for the process, which RSS misses. That is why parakeet-mlx shows about 900 MB of RSS but over 6 GB of footprint. It can come out lower than RSS for engines that map large read-only model files, because footprint leaves out clean file pages the OS can drop. It does not count memory that system services hold for the process, so Neural Engine buffers owned by the system's ANE service may be missing for the CoreML engines.

**Other apps skew CPU numbers.** Anything else running, Screenpipe in particular, adds load and can slow engines down. The table header says whether Screenpipe was running and what the Mac drew power from. Close other recorders before a run you plan to keep.

## Dataset and license

The audio and transcripts come from the [AMI Meeting Corpus](https://groups.inf.ed.ac.uk/ami/corpus/), meeting ES2004a, headset mix, with the manual annotations release 1.6.2. AMI is licensed under [Creative Commons Attribution 4.0](https://creativecommons.org/licenses/by/4.0/). Credit goes to the AMI Consortium. The reference paper is:

> Jean Carletta et al. "The AMI Meeting Corpus: A Pre-Announcement." Machine Learning for Multimodal Interaction, 2005.

We use a fixed window from 2:00 to 12:00 (600 seconds, 1,311 reference words, four speakers, 389 of the words said over someone else). The smoke clip is 2:00 to 3:00. We never commit the audio. `prepare_data.py` downloads it each time from the AMI site.

The AMI server sometimes answers "403 Forbidden" for a few seconds at a time. `prepare_data.py` retries, so a run may pause there briefly.

## Results

### Full run, 10 minute clip

Apple M5 Max, 64 GB, macOS 26.5.1. Started 2026-11-29T04:55:50+00:00, power: AC Power (battery 82%; charging), Screenpipe not running. Note: Machine not idle: a Swift build in another worktree may have been running, and a virtual machine used about 40% of one core when the run started.

1,333 reference words after the normalizer (1,311 before it). Each speed and memory number is the median of three runs, and all three runs of every engine wrote the same text.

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

What stands out:

- Parakeet through FluidAudio is the most accurate here and also among the fastest. Its peak footprint is 154 MB (v2) and 177 MB (v3). v2 and v3 differ by 0.3 points, which is four words. That is noise.
- v3 used three times the CPU of v2 (259% against 86% on average) for the same work. I don't know why. It matters on a small Mac that is also capturing the screen.
- parakeet-mlx runs the same v2 model as FluidAudio, but its footprint is 6.4 GB. RSS (925 MB) hides almost all of that, because MLX keeps its buffers on the GPU.
- whisper.cpp large-v3-turbo went from 73.4% to 28.8% with `--max-context 0`. See [whisper.cpp settings](#whispercpp-settings). It still deletes more words than WhisperKit running the same weights (348 against 242).
- WhisperKit large-v3-turbo is the slowest engine at RTF 0.026, four times slower than Parakeet, and less accurate.

### Smoke run, 60 second clip

This table comes from the earlier version of the scripts: one timed run, no footprint, no overlap split. Apple M5 Max, macOS 26.5.1, on battery, with Screenpipe running. With only 148 reference words, one wrong word moves WER by about 0.7 points, so do not rank engines from it. whisper.cpp ran with its old default settings here.

| Engine | Model | Tier | Runs on | WER | Sub | Del | Ins | RTF | CPU avg % | CPU peak % | Peak RSS MB |
|---|---|---|---|---|---|---|---|---|---|---|---|
| fluidaudio-parakeet-v2 | v2 | light | Neural Engine (CoreML) | 3.9% | 3 | 3 | 0 | 0.011 | 51 | 102 | 114 |
| fluidaudio-parakeet-v3 | v3 | light | Neural Engine (CoreML) | 3.9% | 3 | 2 | 1 | 0.011 | 149 | 298 | 216 |
| parakeet-mlx-tdt-0.6b-v2 | mlx-community/parakeet-tdt-0.6b-v2 | heavy | GPU (MLX) | 4.6% | 4 | 3 | 0 | 0.029 | 96 | 152 | 1449 |
| whispercpp-base.en | base.en | light | GPU (Metal) | 8.5% | 5 | 8 | 0 | 0.022 | 57 | 125 | 390 |
| whispercpp-small.en | small.en | light | GPU (Metal) | 6.5% | 3 | 6 | 1 | 0.029 | 60 | 99 | 888 |
| whisperkit-base.en | base.en | light | Neural Engine (CoreML) | 11.1% | 6 | 10 | 1 | 0.018 | 109 | 189 | 213 |

### Why every engine drops so many words

Every engine has far more deletions than substitutions, 172 to 348 against 30 to 67. I checked three explanations against the AMI word timings. The numbers come from aligning each engine's text with the reference word by word.

**Filler words are a small part of it.** The reference has 62 "um", "uh", "mm-hmm", "mm" and "hmm". The Whisper normalizer deletes those from both the reference and the engine's text, so they never count. It keeps "okay" (30), "yeah" (25) and "right" (8), which is 4.7% of the reference. Engines drop 27 to 38 of those 63 words. Taking them out of both sides lowers WER by only 1.3 to 2.0 points.

**Overlapped speech is most of it.** 389 of the 1,311 reference words (30%) are said while another person is saying a word, by the AMI timings. Engines delete 37% to 55% of those words, against 4% to 17% of the words said alone. Between 55% and 78% of each engine's deletions fall in overlap. The new "WER in overlap" column shows the same thing: 42% to 58% in overlap, 7.6% to 20.5% outside it. For Parakeet v2 the split is 7.6% against 43.9%.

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

- sherpa-onnx with the threshold from its own example found 48 speakers in a meeting with four. Nearly all of its error is confusion. A higher clustering threshold would give fewer speakers, but tuning it on the same clip we score would flatter it, so the table shows the default.
- The 60 second smoke clip is almost all one person. It proves the scripts run but says nothing about telling speakers apart. Use the 10 minute clip for that.

### Diarization results

Full run, 10 minute clip. Apple M5 Max, 64 GB, macOS 26.5.1. Started 2026-11-29T04:58:43+00:00, power: AC Power (battery 84%; charging), Screenpipe not running. Note: Machine not idle: a Swift build in another worktree may have been running, and a virtual machine used about 40% of one core when the run started.

| Diarizer | Setting | Runs on | DER | Miss | False alarm | Confusion | DER without overlap | Speakers (found / real) | RTF | RTF without load | CPU avg % | CPU peak % | Peak RSS MB | Peak footprint MB |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| fluidaudio-offline | offline | Neural Engine (CoreML) | 26.9% | 22.9% | 0.9% | 3.1% | 13.9% | 4 / 4 | 0.003 | 0.002 | 122 | 194 | 267 | 860 |
| fluidaudio-streaming | streaming | Neural Engine (CoreML) | 34.4% | 25.6% | 1.1% | 7.7% | 20.8% | 5 / 4 | 0.005 | 0.004 | 55 | 63 | 321 | 461 |
| sherpa-onnx-wespeaker | wespeaker_en_voxceleb_resnet34_LM.onnx | CPU (ONNX Runtime) | 59.9% | 19.6% | 1.5% | 38.8% | 46.7% | 48 / 4 | 0.097 | 0.094 | 99 | 104 | 330 | 301 |

All three runs of every diarizer wrote the same speaker turns. fluidaudio-offline's footprint (860 MB) is much higher than its RSS (267 MB), so it holds GPU memory too.

Smoke run, 60 second clip, same machine, on battery, from the earlier version of the scripts (one run, no footprint):

| Diarizer | Setting | Runs on | DER | Miss | False alarm | Confusion | DER without overlap | Speakers (found / real) | RTF | CPU avg % | CPU peak % | Peak RSS MB |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| fluidaudio-offline | offline | Neural Engine (CoreML) | 2.4% | 1.7% | 0.7% | 0.0% | 2.4% | 1 / 2 | 0.007 | 0 | 0 | 193 |
| fluidaudio-streaming | streaming | Neural Engine (CoreML) | 4.1% | 2.4% | 1.7% | 0.0% | 4.1% | 1 / 2 | 0.011 | 34 | 68 | 141 |
| sherpa-onnx-wespeaker | wespeaker_en_voxceleb_resnet34_LM.onnx | CPU (ONNX Runtime) | 3.5% | 1.7% | 1.8% | 0.0% | 3.5% | 1 / 2 | 0.120 | 97 | 102 | 219 |

The second speaker talks for a quarter of a second, so every diarizer found one speaker and still scored well. fluidaudio-offline finished in under half a second, too fast for the five-per-second CPU sampler to catch, so its CPU shows 0.

## Which engine for which Mac

These picks rest only on the numbers above, from one machine and one meeting. Recall is a Swift app that transcribes close to real time, so an engine that ships as a Swift package with CoreML models embeds without a Python runtime. FluidAudio and WhisperKit do. parakeet-mlx needs Python. whisper.cpp is C++ and needs a bridge.

### Heavy tier, 64 GB M5 Max (measured)

- **Speech to text: FluidAudio with Parakeet v3.** It ties v2 for the best WER (16.7% against 16.4%, four words apart), runs at RTF 0.006 and has a 177 MB footprint. v3 covers 25 European languages, v2 only English, and this tier has the CPU headroom for v3's higher CPU use. The larger Whisper models lose here on both counts: WhisperKit large-v3-turbo scored 21.0% at four times the time, and whisper.cpp large-v3-turbo 28.8%.
- **Diarization: FluidAudio offline.** DER 26.9% (13.9% without overlap), the right number of speakers, RTF 0.003. Recall can run it over each finished stretch of audio, say every few minutes, and relabel. A 10 minute stretch takes 1.5 seconds here. The streaming mode is the option for live labels while someone talks, at 7.5 points more DER and one extra speaker found.

### Light tier, 8 GB M2 Air (estimate, not measured)

Nothing ran on an M2 Air. These picks are estimates built on three things:

1. The footprint measured here. A model needs the same memory on any Mac. CoreML engines may hold some Neural Engine memory outside the footprint, so leave margin.
2. The RTF measured here, times an assumed slowdown of 10 for an M2 Air against this M5 Max. The assumption comes from core counts and is deliberately pessimistic. This Mac has 18 CPU cores and 40 GPU cores (`sysctl`, `system_profiler`). Apple lists M2 with an 8-core CPU, up to 10 GPU cores and a 15.8 trillion operations per second Neural Engine ([Apple, June 2022](https://www.apple.com/newsroom/2022/06/apple-unveils-m2-with-breakthrough-performance-and-capabilities/)). Four times fewer GPU cores, older cores, and a fanless case that slows down under long load make 10 a safe guess. I could not get Geekbench numbers to check it (browser.geekbench.com refused the request), and I found no Apple figure for the M5 Max Neural Engine. Treat the factor as an assumption until someone runs `./run_all.sh` on an Air.
3. Real time means RTF below 1. With the factor of 10, every engine here stays far below that: the slowest, WhisperKit large-v3-turbo, would land near 0.26. So speed does not decide this tier. Memory and accuracy do.

- **Speech to text: FluidAudio with Parakeet v2.** Best WER (16.4%), smallest footprint (154 MB), estimated RTF about 0.06. Its WER is tied with v3, but it used a third of v3's CPU here (86% against 259%), and an Air runs screen capture on the same 8 cores. The catch is that v2 is English only. If Recall must handle other languages on the Air, use v3 and expect the extra CPU. parakeet-mlx is out on this tier: 6.4 GB of footprint on an 8 GB Mac.
- **Diarization: FluidAudio offline**, run over finished stretches as on the heavy tier. Estimated RTF about 0.03 and 860 MB of footprint while it runs. If 860 MB turns out too much next to everything else on an 8 GB Mac, the streaming mode needs 461 MB and costs 7.5 points of DER.

### What would change the picks

- Measuring on an Air. If the real slowdown is far worse than 10, or the Neural Engine memory that footprint misses is large, the light tier may need smaller models.
- Measuring FluidAudio's streaming transcription. We timed batch transcription only. FluidAudio documents a sliding-window streaming mode (`SlidingWindowAsrManager`), and WhisperKit and whisper.cpp both document streaming too. If FluidAudio's streaming mode loses much accuracy, the gap to WhisperKit shrinks.
- More meetings. One 10 minute AMI clip cannot rank engines that are a point or two apart.
- Needing languages outside v3's 25. Then Whisper (99 languages) comes back in, and WhisperKit large-v3-turbo is the most accurate Whisper here.
- A clean run without anything else using the Mac. This run had a virtual machine going, and maybe a Swift build.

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
