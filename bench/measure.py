"""Run a command and record how long it took and how much CPU and RAM it used.

Usage:
  uv run python measure.py --out timing.json -- <command> [args...]

Every engine runner is a shell script that starts other programs, so we watch
the whole process tree (the command plus all of its children), not only the
first process.

What the numbers mean:
  wall_seconds   real time from start to finish, including model loading
  cpu_avg_pct    average CPU use. 100 means one core fully busy, so 400 means
                 four busy cores
  cpu_peak_pct   highest CPU use seen in one sample
  rss_peak_mb    highest resident memory (RSS) of the tree, in megabytes

RSS is a lower bound for engines that use the GPU (Metal) or the Neural Engine
(CoreML). Model weights loaded there can live in memory the OS does not count
toward the process RSS, so the real memory cost can be higher than reported.
"""

import argparse
import json
import subprocess
import sys
import time
from pathlib import Path

import psutil

# Five samples per second is enough to catch peaks without the watcher itself
# using noticeable CPU.
SAMPLE_SECONDS = 0.2


def process_tree(root: psutil.Process) -> list[psutil.Process]:
    """Return the root process and every process it started, at this moment."""
    try:
        return [root, *root.children(recursive=True)]
    except psutil.NoSuchProcess:
        return []


def sample(root: psutil.Process, seen: dict[int, psutil.Process]) -> tuple[float, float]:
    """Return (total CPU percent, total RSS in bytes) for the tree right now.

    psutil measures CPU percent as "time used since the last call on this same
    Process object". So we keep one object per pid in `seen` and reuse it. The
    first call on a new process returns 0, which slightly under-counts very
    short-lived helpers. That is fine for runs that take many seconds.
    """
    cpu_total = 0.0
    rss_total = 0
    for proc in process_tree(root):
        tracked = seen.setdefault(proc.pid, proc)
        try:
            cpu_total += tracked.cpu_percent(interval=None)
            rss_total += tracked.memory_info().rss
        except (psutil.NoSuchProcess, psutil.AccessDenied):
            continue
    return cpu_total, rss_total


def measure(command: list[str]) -> dict:
    """Start the command, sample it until it exits, and summarise."""
    start = time.monotonic()
    child = subprocess.Popen(command)
    root = psutil.Process(child.pid)
    seen: dict[int, psutil.Process] = {}
    cpu_samples = []
    rss_peak = 0

    while child.poll() is None:
        cpu, rss = sample(root, seen)
        cpu_samples.append(cpu)
        rss_peak = max(rss_peak, rss)
        time.sleep(SAMPLE_SECONDS)

    wall = time.monotonic() - start
    # The very first sample is always 0 (see `sample`), so leave it out.
    useful = cpu_samples[1:] or [0.0]
    return {
        "command": command,
        "exit_code": child.returncode,
        "wall_seconds": round(wall, 3),
        "cpu_avg_pct": round(sum(useful) / len(useful), 1),
        "cpu_peak_pct": round(max(useful), 1),
        "rss_peak_mb": round(rss_peak / 1_000_000, 1),
        "samples": len(cpu_samples),
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--out", required=True, type=Path, help="where to write the timing JSON")
    parser.add_argument("command", nargs=argparse.REMAINDER, help="command to run, after --")
    args = parser.parse_args()

    command = args.command[1:] if args.command[:1] == ["--"] else args.command
    if not command:
        parser.error("give the command to measure after --")

    result = measure(command)
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps(result))
    sys.exit(result["exit_code"])


if __name__ == "__main__":
    main()
