"""Join the speech-to-text and diarization tables into results/RESULTS.md.

Usage:
  uv run python write_results.py [results dir]   # default results/

run_all.sh calls this last. It reads results/asr.md and
results/diarization.md, which run_asr.sh and run_diarization.sh write, and
results/conditions.json, which run_all.sh writes when it starts (power source
and whether Screenpipe was running). It adds a short note on how to read them. A missing table is reported as "not
run" instead of failing, so a half-finished run still gives a useful file.
"""

import json
import sys
from datetime import datetime, timezone
from pathlib import Path

from conditions import describe

RESULTS_DIR = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).parent / "results"

HOW_TO_READ = """\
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
"""


def section(title: str, table_file: str, command: str) -> str:
    path = RESULTS_DIR / table_file
    body = path.read_text() if path.exists() else f"Not run. Run `{command}` to fill this in.\n"
    return f"## {title}\n\n{body}\n"


def run_conditions() -> str:
    """The power and Screenpipe line run_all.sh recorded when it started."""
    path = RESULTS_DIR / "conditions.json"
    if not path.exists():
        return "Power source and background apps were not recorded for this run."
    return "When run_all.sh started: " + describe(json.loads(path.read_text()))


def main() -> None:
    finished = datetime.now(timezone.utc).isoformat(timespec="seconds")
    text = (
        "# Recall benchmark results\n\n"
        f"Written {finished}. See README.md for how these numbers are made.\n\n"
        f"{run_conditions()}\n\n"
        + section("Speech to text", "asr.md", "./run_asr.sh")
        + section("Who spoke when (diarization)", "diarization.md", "./run_diarization.sh")
        + section("sherpa-onnx threshold sweep", "sherpa_threshold_sweep.md", "uv run python tune_sherpa.py")
        + HOW_TO_READ
    )
    RESULTS_DIR.mkdir(exist_ok=True)
    (RESULTS_DIR / "RESULTS.md").write_text(text)
    print(text)


if __name__ == "__main__":
    main()
