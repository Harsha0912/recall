"""Join the speech-to-text and diarization tables into results/RESULTS.md.

Usage:
  uv run python write_results.py

run_all.sh calls this last. It reads results/asr.md and
results/diarization.md, which run_asr.sh and run_diarization.sh write, and
adds a short note on how to read them. A missing table is reported as "not
run" instead of failing, so a half-finished run still gives a useful file.
"""

from datetime import datetime, timezone
from pathlib import Path

RESULTS_DIR = Path(__file__).parent / "results"

HOW_TO_READ = """\
## How to read this

- WER is the share of words the engine got wrong. DER is the share of speech
  time where the diarizer named the wrong speaker, missed speech, or heard
  speech in silence. Lower is better for both.
- RTF is processing time divided by audio length. 0.05 means 10 minutes of
  audio took 30 seconds. Lower is faster. It includes loading the model,
  which Recall would do only once.
- CPU 100% means one core fully busy. Other apps running at the same time,
  Screenpipe in particular, push these numbers up.
- Peak RSS is a lower bound for engines on the GPU or Neural Engine, because
  memory used there is not always counted.
- Tier says which Recall setting an engine is a candidate for. Light means
  an 8 GB MacBook Air. Heavy means a Mac with plenty of memory.
- Results come from one machine and one 10 minute meeting. Treat small gaps
  between engines as noise.
"""


def section(title: str, table_file: str, command: str) -> str:
    path = RESULTS_DIR / table_file
    body = path.read_text() if path.exists() else f"Not run. Run `{command}` to fill this in.\n"
    return f"## {title}\n\n{body}\n"


def main() -> None:
    finished = datetime.now(timezone.utc).isoformat(timespec="seconds")
    text = (
        "# Recall benchmark results\n\n"
        f"Written {finished}. See README.md for how these numbers are made.\n\n"
        + section("Speech to text", "asr.md", "./run_asr.sh")
        + section("Who spoke when (diarization)", "diarization.md", "./run_diarization.sh")
        + HOW_TO_READ
    )
    RESULTS_DIR.mkdir(exist_ok=True)
    (RESULTS_DIR / "RESULTS.md").write_text(text)
    print(text)


if __name__ == "__main__":
    main()
