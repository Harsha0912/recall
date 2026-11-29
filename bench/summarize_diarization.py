"""Collect every diarizer's results into results/diarization.json and .md.

Usage:
  uv run python summarize_diarization.py <engines dir> <clip.wav> [--mode smoke]

run_diarization.sh calls this at the end with engines dir
results/diarization. For each diarizer it reads three small files from
results/diarization/<id>/: meta.json (what was run), timing.json (from
measure.py) and der.json (from score_der.py). A diarizer that crashed has no
der.json and shows up as "failed".
"""

import argparse
import json
from datetime import datetime, timezone
from pathlib import Path

from summarize import audio_seconds, machine_name, read_json


def engine_row(engine_dir: Path, clip_seconds: float) -> dict:
    """Merge one diarizer's meta, timing and DER into one record."""
    row = read_json(engine_dir / "meta.json") or {"id": engine_dir.name}
    timing = read_json(engine_dir / "timing.json")
    der = read_json(engine_dir / "der.json")
    row["status"] = "ok" if timing and timing["exit_code"] == 0 and der else "failed"
    if timing:
        row.update({key: timing[key] for key in
                    ("wall_seconds", "cpu_avg_pct", "cpu_peak_pct", "rss_peak_mb")})
        row["rtf"] = round(timing["wall_seconds"] / clip_seconds, 4)
    if der:
        row.update(der)
    return row


def markdown_table(rows: list[dict]) -> str:
    header = (
        "| Diarizer | Setting | Runs on | DER | Miss | False alarm | Confusion | "
        "DER without overlap | Speakers (found / real) | RTF | CPU avg % | "
        "CPU peak % | Peak RSS MB |\n"
        "|---|---|---|---|---|---|---|---|---|---|---|---|---|\n"
    )
    lines = []
    for row in rows:
        if row["status"] != "ok":
            lines.append(f"| {row['id']} | {row.get('setting', '')} | "
                         f"{row.get('runs_on', '')} | failed | | | | | | | | | |")
            continue
        full = row["with_overlap"]
        lines.append(
            f"| {row['id']} | {row['setting']} | {row['runs_on']} | "
            f"{full['der']:.1%} | {full['miss']:.1%} | {full['false_alarm']:.1%} | "
            f"{full['confusion']:.1%} | {row['without_overlap']['der']:.1%} | "
            f"{row['hypothesis_speakers']} / {row['reference_speakers']} | "
            f"{row['rtf']:.3f} | {row['cpu_avg_pct']:.0f} | {row['cpu_peak_pct']:.0f} | "
            f"{row['rss_peak_mb']:.0f} |"
        )
    return header + "\n".join(lines) + "\n"


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("engines_dir", type=Path, help="usually results/diarization")
    parser.add_argument("clip", type=Path)
    parser.add_argument("--mode", default="full", help="full or smoke, recorded in the output")
    args = parser.parse_args()

    clip_seconds = audio_seconds(args.clip)
    engine_dirs = sorted(path for path in args.engines_dir.iterdir() if path.is_dir())
    rows = [engine_row(path, clip_seconds) for path in engine_dirs]

    summary = {
        "mode": args.mode,
        "clip": args.clip.name,
        "clip_seconds": round(clip_seconds, 2),
        "machine": machine_name(),
        "finished_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "engines": rows,
    }
    results_dir = args.engines_dir.parent
    (results_dir / "diarization.json").write_text(json.dumps(summary, indent=2) + "\n")

    table = markdown_table(rows)
    note = (
        f"Clip: {args.clip.name} ({clip_seconds:.0f} s), mode: {args.mode}, "
        f"machine: {summary['machine']}.\n\n"
        "DER is the share of speech time labelled wrong, with a 0.25 s collar. "
        "Miss, false alarm and confusion add up to DER. RTF is processing time "
        "divided by audio length, so lower is faster. Wall time includes loading "
        "the models. Peak RSS is a lower bound for engines that run on the Neural "
        "Engine (CoreML).\n\n"
    )
    (results_dir / "diarization.md").write_text(note + table)
    print(note + table)


if __name__ == "__main__":
    main()
