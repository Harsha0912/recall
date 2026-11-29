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
