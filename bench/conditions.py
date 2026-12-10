"""Record what the Mac was doing when a benchmark run started.

Usage:
  uv run python conditions.py --out results/asr/conditions.json

run_asr.sh, run_diarization.sh and run_all.sh call this first. It writes:
  started_at          UTC time the run started
  power_source        what `pmset -g batt` says the Mac draws from, for
                      example "AC Power" or "Battery Power"
  battery             the battery line, for example "74%; charging"
  screenpipe_running  true if a process with "screenpipe" in its name is
                      running (the app is "screenpipe-app"). It
                      records the screen all day and uses CPU, so CPU numbers
                      from a run with it are higher than they would be alone.
  note                anything you put in the BENCH_NOTE environment
                      variable, for example
                      BENCH_NOTE="another build was running" ./run_all.sh

Speed changes on battery (macOS may slow the chip down to save power), so
every table header repeats these lines.
"""

import argparse
import json
import os
import re
import subprocess
from datetime import datetime, timezone
from pathlib import Path


def power_state() -> dict:
    """Read the power source and battery line from `pmset -g batt`."""
    try:
        output = subprocess.run(
            ["pmset", "-g", "batt"], capture_output=True, text=True, check=True
        ).stdout
    except (OSError, subprocess.CalledProcessError):
        return {"power_source": "unknown", "battery": "unknown"}
    # First line: Now drawing from 'AC Power'
    source = re.search(r"drawing from '([^']+)'", output)
    # Battery line: -InternalBattery-0 (id=1234)	74%; charging; 0:52 remaining present: true
    battery = re.search(r"(\d+%; [^;]+)", output)
    return {
        "power_source": source.group(1) if source else "unknown",
        "battery": battery.group(1) if battery else "no battery",
    }


def screenpipe_running() -> bool:
    """True if any process name contains "screenpipe", ignoring case."""
    return subprocess.run(["pgrep", "-i", "screenpipe"], capture_output=True).returncode == 0


def conditions() -> dict:
    return {
        "started_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        **power_state(),
        "screenpipe_running": screenpipe_running(),
        "note": os.environ.get("BENCH_NOTE", ""),
    }


def describe(state: dict) -> str:
    """One line for the top of a results table."""
    screenpipe = "running" if state["screenpipe_running"] else "not running"
    line = (f"Started {state['started_at']}, power: {state['power_source']} "
            f"(battery {state['battery']}), Screenpipe {screenpipe}.")
    if state.get("note"):
        line += f" Note: {state['note']}"
    return line


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--out", required=True, type=Path, help="where to write the JSON")
    args = parser.parse_args()

    state = conditions()
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(state, indent=2) + "\n")
    print(describe(state))


if __name__ == "__main__":
    main()
