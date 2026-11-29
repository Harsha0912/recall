"""Collect every engine's results into results/asr.json and results/asr.md.

Usage:
  uv run python summarize.py <engines dir> <clip.wav> [--mode smoke]

run_asr.sh calls this at the end with engines dir results/asr. For each
engine it reads three small files from results/asr/<engine id>/: meta.json (what was run), timing.json (from
measure.py) and wer.json (from score_wer.py). An engine that crashed has no
wer.json and shows up as "failed".
"""

import argparse
import json
import platform
import subprocess
import wave
from datetime import datetime, timezone
from pathlib import Path


def audio_seconds(wav_path: Path) -> float:
    """Length of a WAV file in seconds."""
    with wave.open(str(wav_path)) as audio:
        return audio.getnframes() / audio.getframerate()


def read_json(path: Path) -> dict | None:
    return json.loads(path.read_text()) if path.exists() else None


def machine_name() -> str:
    """Chip name, for example 'Apple M5 Max', so results say where they ran."""
    try:
        chip = subprocess.run(
            ["sysctl", "-n", "machdep.cpu.brand_string"],
            capture_output=True, text=True, check=True,
        ).stdout.strip()
    except (OSError, subprocess.CalledProcessError):
        chip = platform.processor()
    return f"{chip}, macOS {platform.mac_ver()[0]}"


def engine_row(engine_dir: Path, clip_seconds: float) -> dict:
    """Merge one engine's meta, timing and WER into one flat record."""
    row = read_json(engine_dir / "meta.json") or {"id": engine_dir.name}
    timing = read_json(engine_dir / "timing.json")
    wer = read_json(engine_dir / "wer.json")
    row["status"] = "ok" if timing and timing["exit_code"] == 0 and wer else "failed"
    if timing:
        row.update({key: timing[key] for key in
                    ("wall_seconds", "cpu_avg_pct", "cpu_peak_pct", "rss_peak_mb")})
        # Real-time factor: 0.05 means 10 minutes of audio took 30 seconds.
        row["rtf"] = round(timing["wall_seconds"] / clip_seconds, 4)
    if wer:
        row.update(wer)
    return row


def markdown_table(rows: list[dict]) -> str:
    header = (
        "| Engine | Model | Tier | Runs on | WER | Sub | Del | Ins | RTF | "
        "CPU avg % | CPU peak % | Peak RSS MB |\n"
        "|---|---|---|---|---|---|---|---|---|---|---|---|\n"
    )
    lines = []
    for row in rows:
        if row["status"] != "ok":
            lines.append(f"| {row['id']} | {row.get('model', '')} | {row.get('tier', '')} | "
                         f"{row.get('runs_on', '')} | failed | | | | | | | |")
            continue
        lines.append(
            f"| {row['id']} | {row['model']} | {row['tier']} | {row['runs_on']} | "
            f"{row['wer']:.1%} | {row['substitutions']} | {row['deletions']} | "
            f"{row['insertions']} | {row['rtf']:.3f} | {row['cpu_avg_pct']:.0f} | "
            f"{row['cpu_peak_pct']:.0f} | {row['rss_peak_mb']:.0f} |"
        )
    return header + "\n".join(lines) + "\n"


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("engines_dir", type=Path, help="usually results/asr")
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
    # The summary files sit next to the engines folder: results/asr.json.
    results_dir = args.engines_dir.parent
    (results_dir / "asr.json").write_text(json.dumps(summary, indent=2) + "\n")

    table = markdown_table(rows)
    note = (
        f"Clip: {args.clip.name} ({clip_seconds:.0f} s), mode: {args.mode}, "
        f"machine: {summary['machine']}.\n\n"
        "RTF is processing time divided by audio length, so lower is faster. "
        "Wall time includes loading the model. Peak RSS is a lower bound for "
        "engines that run on the GPU (Metal) or Neural Engine (CoreML), because "
        "memory used there is not always counted in RSS.\n\n"
    )
    (results_dir / "asr.md").write_text(note + table)
    print(note + table)


if __name__ == "__main__":
    main()
