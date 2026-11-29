"""Write speaker turns as an RTTM file, the standard format for diarization.

Each line of an RTTM file is one speaker turn:
  SPEAKER <file id> 1 <start seconds> <duration seconds> <NA> <NA> <speaker> <NA> <NA>

prepare_data.py writes the reference turns in the same format, so
score_der.py can compare the two files line by line.
"""

from pathlib import Path


def write_rttm(path: Path, file_id: str, turns: list[tuple[float, float, str]]) -> None:
    """Write (start, end, speaker) turns. Turns of zero length are skipped."""
    lines = [
        f"SPEAKER {file_id} 1 {start:.3f} {end - start:.3f} <NA> <NA> {speaker} <NA> <NA>"
        for start, end, speaker in turns
        if end > start
    ]
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("\n".join(lines) + "\n")
