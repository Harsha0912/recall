"""Collect every diarizer's results into results/diarization.json and .md.

Usage:
  uv run python summarize_diarization.py <engines dir> <clip.wav> [--mode partial|smoke]

run_diarization.sh calls this at the end with engines dir
results/diarization. For each diarizer it reads the same kind of files as
summarize.py does for speech to text: meta.json, timing-1.json to -3 and
short-timing-*.json (measure.py), hypothesis-*.rttm, der.json (score_der.py,
from the first timed run) and conditions.json one level up. Speed, CPU and
memory are the median of the three timed runs. A diarizer that crashed has
no der.json and shows up as "failed".
"""

import argparse
import json
from datetime import datetime, timezone
from pathlib import Path

from summarize import (
    audio_seconds,
    conditions_line,
    different_output_note,
    machine_name,
    number,
    read_json,
    timing_summary,
)


def engine_row(engine_dir: Path, clip_seconds: float) -> dict:
    """Merge one diarizer's meta, timing and DER into one record."""
    row = read_json(engine_dir / "meta.json") or {"id": engine_dir.name}
    timing = timing_summary(engine_dir, clip_seconds, "hypothesis-*.rttm")
    der = read_json(engine_dir / "der.json")
    row["status"] = "ok" if timing.get("all_runs_ok") and der else "failed"
    row.update(timing)
    if der:
        row.update(der)
    return row


def markdown_table(rows: list[dict]) -> str:
    header = (
        "| Diarizer | Setting | Runs on | DER | Miss | False alarm | Confusion | "
        "DER without overlap | Speakers (found / real) | RTF | RTF without load | "
        "CPU avg % | CPU peak % | Peak RSS MB | Peak footprint MB |\n"
        "|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|\n"
    )
    lines = []
    for row in rows:
        if row["status"] != "ok":
            lines.append(f"| {row['id']} | {row.get('setting', '')} | "
                         f"{row.get('runs_on', '')} | failed |" + " |" * 11)
            continue
        full = row["with_overlap"]
        lines.append(
            f"| {row['id']} | {row['setting']} | {row['runs_on']} | "
            f"{full['der']:.1%} | {full['miss']:.1%} | {full['false_alarm']:.1%} | "
            f"{full['confusion']:.1%} | {row['without_overlap']['der']:.1%} | "
            f"{row['hypothesis_speakers']} / {row['reference_speakers']} | "
            f"{row['rtf']:.3f} | {number(row.get('rtf_without_load'), '.3f')} | "
            f"{row['cpu_avg_pct']:.0f} | {row['cpu_peak_pct']:.0f} | "
            f"{row['rss_peak_mb']:.0f} | {number(row['footprint_peak_mb'], '.0f')} |"
        )
    return header + "\n".join(lines) + "\n"


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("engines_dir", type=Path, help="usually results/diarization")
    parser.add_argument("clip", type=Path)
    parser.add_argument("--mode", default="full", help="full, partial or smoke, recorded in the output")
    args = parser.parse_args()

    clip_seconds = audio_seconds(args.clip)
    engine_dirs = sorted(path for path in args.engines_dir.iterdir() if path.is_dir())
    rows = [engine_row(path, clip_seconds) for path in engine_dirs]

    summary = {
        "mode": args.mode,
        "clip": args.clip.name,
        "clip_seconds": round(clip_seconds, 2),
        "machine": machine_name(),
        "conditions": read_json(args.engines_dir / "conditions.json"),
        "finished_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "engines": rows,
    }
    results_dir = args.engines_dir.parent
    (results_dir / "diarization.json").write_text(json.dumps(summary, indent=2) + "\n")

    table = markdown_table(rows)
    note = (
        f"Clip: {args.clip.name} ({clip_seconds:.0f} s), mode: {args.mode}, "
        f"machine: {summary['machine']}.\n"
        f"{conditions_line(args.engines_dir)}\n\n"
        "DER is the share of speech time labelled wrong, with a 0.25 s collar. "
        "Miss, false alarm and confusion add up to DER and come from the first "
        "timed run. Speed, CPU and memory are the median of three timed runs. "
        "RTF is processing time divided by audio length, so lower is faster, and "
        "it includes loading the models. RTF without load is an estimate that "
        "takes loading out (see README.md). Peak footprint counts GPU memory "
        "that RSS misses, but neither counts Neural Engine memory held by the "
        "system. sherpa-onnx-wespeaker uses the clustering threshold that "
        "tune_sherpa.py picked on a different meeting (AMI ES2002a). "
        "sherpa-onnx-wespeaker-oracle is told the real number of speakers, "
        "which Recall will never know, so it is a reference, not a "
        "comparable result.\n\n"
    )
    text = note + table + "\n" + different_output_note(rows, "speaker turns")
    (results_dir / "diarization.md").write_text(text)
    print(text)


if __name__ == "__main__":
    main()
