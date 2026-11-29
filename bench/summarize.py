"""Collect every engine's results into results/asr.json and results/asr.md.

Usage:
  uv run python summarize.py <asr dir> [--mode smoke]

run_asr.sh calls this at the end with asr dir results/asr. It reads:

  whole/<clip>/<engine id>/   the whole-file runs, one folder per clip:
    meta.json              what was run
    timing-1.json ... -3   one file per timed run (measure.py)
    short-timing-*.json    timed runs on the 60 second clip (full run only)
    hypothesis-*.txt       what the engine wrote in each timed run
    wer.json               WER of the first timed run (score_wer.py)
  chunked/<clip>/<engine id>-<chunking>/result.json
                           the chunked (live-like) runs (chunked.py)
  conditions.json          what the Mac was plugged into and whether
                           Screenpipe was running (conditions.py)

Each speed, CPU and memory number for whole-file runs is the median of the
three timed runs, so one run slowed by something else on the Mac does not
decide the result. An engine that crashed has no wer.json and shows up as
"failed".
"""

import argparse
import json
import platform
import statistics
import subprocess
import wave
from datetime import datetime, timezone
from pathlib import Path

from conditions import describe

TIMING_KEYS = ("wall_seconds", "cpu_avg_pct", "cpu_peak_pct", "rss_peak_mb", "footprint_peak_mb")
# The short clip is the first 60 seconds of the 10 minute clip.
SHORT_CLIP_SECONDS = 60.0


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


def median_or_none(values: list) -> float | None:
    """Median of the values that exist. None if there are none."""
    present = [value for value in values if value is not None]
    return round(statistics.median(present), 3) if present else None


def timing_summary(engine_dir: Path, clip_seconds: float, output_glob: str) -> dict:
    """Median speed, CPU and memory over the timed runs, plus two checks.

    output_glob names the files each run wrote, such as "hypothesis-*.txt".
    "same_output_every_run" is false if one run wrote something different.
    "rtf_without_load" estimates speed with model loading taken out. Loading
    costs about the same on the 60 second clip and the 10 minute clip, so the
    gap between the two wall times is the time spent on the extra 540 seconds
    of audio.
    """
    runs = [read_json(path) for path in sorted(engine_dir.glob("timing-*.json"))]
    if not runs:
        return {"timed_runs": 0}
    summary = {key: median_or_none([run.get(key) for run in runs]) for key in TIMING_KEYS}
    summary["timed_runs"] = len(runs)
    summary["all_runs_ok"] = all(run["exit_code"] == 0 for run in runs)
    summary["wall_seconds_each_run"] = [run["wall_seconds"] for run in runs]
    # Real-time factor: 0.05 means 10 minutes of audio took 30 seconds.
    summary["rtf"] = round(summary["wall_seconds"] / clip_seconds, 4)

    outputs = {path.read_text() for path in engine_dir.glob(output_glob)}
    summary["same_output_every_run"] = len(outputs) == 1

    short_runs = [read_json(path) for path in sorted(engine_dir.glob("short-timing-*.json"))]
    short_wall = median_or_none([run["wall_seconds"] for run in short_runs if run["exit_code"] == 0])
    if short_wall is not None and clip_seconds > SHORT_CLIP_SECONDS:
        summary["short_clip_wall_seconds"] = short_wall
        extra_seconds = summary["wall_seconds"] - short_wall
        summary["rtf_without_load"] = round(extra_seconds / (clip_seconds - SHORT_CLIP_SECONDS), 4)
    return summary


def engine_row(engine_dir: Path, clip_seconds: float) -> dict:
    """Merge one engine's meta, timing and WER into one flat record."""
    row = read_json(engine_dir / "meta.json") or {"id": engine_dir.name}
    timing = timing_summary(engine_dir, clip_seconds, "hypothesis-*.txt")
    wer = read_json(engine_dir / "wer.json")
    row["status"] = "ok" if timing.get("all_runs_ok") and wer else "failed"
    row.update(timing)
    if wer:
        row.update(wer)
    return row


def number(value, pattern: str) -> str:
    """Format a number for the table, or leave the cell empty if it is missing."""
    return "" if value is None else format(value, pattern)


def conditions_line(engines_dir: Path) -> str:
    state = read_json(engines_dir / "conditions.json")
    return describe(state) if state else "Power source and background apps were not recorded."


def different_output_note(rows: list[dict], what: str) -> str:
    """A sentence naming engines whose timed runs did not all write the same thing."""
    changed = [row["id"] for row in rows if row["status"] == "ok" and not row["same_output_every_run"]]
    if not changed:
        return f"Every engine wrote the same {what} in all three timed runs.\n"
    return (f"These engines wrote different {what} across the three timed runs, so their "
            f"score comes from the first run: {', '.join(changed)}.\n")


def markdown_table(rows: list[dict]) -> str:
    header = (
        "| Engine | Model | Tier | Runs on | WER | Sub | Del | Ins | "
        "WER outside overlap | WER in overlap | RTF | RTF without load | "
        "CPU avg % | CPU peak % | Peak RSS MB | Peak footprint MB |\n"
        "|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|\n"
    )
    lines = []
    for row in rows:
        if row["status"] != "ok":
            lines.append(f"| {row['id']} | {row.get('model', '')} | {row.get('tier', '')} | "
                         f"{row.get('runs_on', '')} | failed |" + " |" * 11)
            continue
        lines.append(
            f"| {row['id']} | {row['model']} | {row['tier']} | {row['runs_on']} | "
            f"{row['wer']:.1%} | {row['substitutions']} | {row['deletions']} | "
            f"{row['insertions']} | {number(row.get('wer_outside_overlap'), '.1%')} | "
            f"{number(row.get('wer_in_overlap'), '.1%')} | {row['rtf']:.3f} | "
            f"{number(row.get('rtf_without_load'), '.3f')} | {row['cpu_avg_pct']:.0f} | "
            f"{row['cpu_peak_pct']:.0f} | {row['rss_peak_mb']:.0f} | "
            f"{number(row['footprint_peak_mb'], '.0f')} |"
        )
    return header + "\n".join(lines) + "\n"


CLIP_TITLES = {
    "ami_10min": "AMI meeting ES2004a, 10 minutes, four people who talk over each other",
    "librispeech_10min": "LibriSpeech test-clean, about 10 minutes, one person reading at a time",
    "ami_60s": "AMI meeting ES2004a, first 60 seconds",
}


def chunked_table(rows: list[dict]) -> str:
    header = (
        "| Clip | Engine | Chunking | Chunks | WER | Sub | Del | Ins | WER outside overlap | "
        "WER in overlap | Latency median s | Latency p95 s | RTF |\n"
        "|---|---|---|---|---|---|---|---|---|---|---|---|---|\n"
    )
    lines = [
        f"| {row['clip']} | {row['engine']} | {row['chunking']} | {number(row['chunks'], 'd')} | "
        f"{row['wer']:.1%} | {row['substitutions']} | {row['deletions']} | {row['insertions']} | "
        f"{number(row.get('wer_outside_overlap'), '.1%')} | {number(row.get('wer_in_overlap'), '.1%')} | "
        f"{number(row['latency_median_seconds'], '.2f')} | {number(row['latency_p95_seconds'], '.2f')} | "
        f"{row['rtf']:.3f} |"
        for row in rows
    ]
    return header + "\n".join(lines) + "\n"


CHUNKED_NOTE = (
    "Chunked (live-like) transcription. Each engine loads its model once and "
    "gets the clip one chunk at a time: fixed15 and fixed30 cut every 15 or 30 "
    "seconds, vad cuts at pauses found by the Silero voice activity detector "
    "(at most 30 seconds, silence is not sent), builtin is FluidAudio's own "
    "streaming mode (11 second chunks with 2 seconds of context on each side). "
    "Latency is the time from the end of a chunk to its text, with the clip "
    "played at normal speed and the model already loaded. builtin reports no "
    "per-chunk times, so its latency is empty. One run each, so treat small "
    "gaps as noise. See chunked.py.\n\n"
)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("asr_dir", type=Path, help="usually results/asr")
    parser.add_argument("--mode", default="full", help="full or smoke, recorded in the output")
    args = parser.parse_args()

    clips_dir = Path(__file__).resolve().parent / ".cache" / "clips"
    clips = {}
    for clip_dir in sorted((args.asr_dir / "whole").iterdir()):
        clip_seconds = audio_seconds(clips_dir / f"{clip_dir.name}.wav")
        engine_dirs = sorted(path for path in clip_dir.iterdir() if path.is_dir())
        clips[clip_dir.name] = {
            "clip_seconds": round(clip_seconds, 2),
            "engines": [engine_row(path, clip_seconds) for path in engine_dirs],
        }
    chunked = [json.loads(path.read_text())
               for path in sorted((args.asr_dir / "chunked").glob("*/*/result.json"))]

    summary = {
        "mode": args.mode,
        "machine": machine_name(),
        "conditions": read_json(args.asr_dir / "conditions.json"),
        "finished_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "clips": clips,
        "chunked": chunked,
    }
    # The summary files sit next to the asr folder: results/asr.json.
    results_dir = args.asr_dir.parent
    (results_dir / "asr.json").write_text(json.dumps(summary, indent=2) + "\n")

    text = (
        f"Mode: {args.mode}, machine: {summary['machine']}.\n"
        f"{conditions_line(args.asr_dir)}\n\n"
        "Whole-file runs: each engine gets the whole clip at once. Speed, CPU and "
        "memory are the median of three timed runs. RTF is processing time "
        "divided by audio length, so lower is faster, and it includes loading the "
        "model. RTF without load is an estimate that takes loading out (see "
        "README.md). WER comes from the first run. WER outside and in overlap "
        "split the errors by whether someone else was talking at the same moment "
        "(AMI only, LibriSpeech has one speaker at a time). Peak RSS misses memory "
        "on the GPU (Metal). Peak footprint counts it, but neither counts Neural "
        "Engine memory held by the system.\n\n"
    )
    for name, clip in clips.items():
        rows = clip["engines"]
        text += (f"### Whole file: {CLIP_TITLES.get(name, name)} ({clip['clip_seconds']:.0f} s)\n\n"
                 + markdown_table(rows) + "\n" + different_output_note(rows, "text") + "\n")
    if chunked:
        text += "### Chunked (live-like) transcription\n\n" + CHUNKED_NOTE + chunked_table(chunked)
    (results_dir / "asr.md").write_text(text)
    print(text)


if __name__ == "__main__":
    main()
