#!/usr/bin/env python3
import json
from pathlib import Path
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[1]
PREFIX = "WORKDAY_V1 "


def git(*args):
    return subprocess.check_output(
        ["git", *args], cwd=ROOT, stderr=subprocess.DEVNULL, text=True, timeout=15
    ).strip()


def run():
    report = {
        "fixture": "workday-v1",
        "status": "fail",
        "skipped": ["live_capture", "live_gaps", "device_resources", "asr", "gui"],
    }
    try:
        report["revision"] = git("rev-parse", "HEAD")
        report["dirty"] = bool(git("status", "--porcelain", "-z"))
        result = subprocess.run(
            [
                "taskpolicy", "-b", "nice", "-n", "10", "swift", "test", "-j", "6",
                "--skip-update", "--disable-automatic-resolution", "--filter", "syntheticWorkday",
            ],
            cwd=ROOT,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            timeout=1800,
            stderr=subprocess.STDOUT,
            text=True,
            errors="replace",
        )
        report["test_exit"] = result.returncode
        rows = [line[len(PREFIX):] for line in result.stdout.splitlines() if line.startswith(PREFIX)]
        if len(rows) != 1:
            report["failure"] = "missing_or_duplicate_fixture_report"
            return report
        counts = json.loads(rows[0])
        required = {
            "queries", "search_correct", "mcp_correct", "missing_events",
            "storage_and_exclusion", "excluded_hits", "elapsed_us", "cpu_us",
        }
        if not (isinstance(counts, dict) and required <= counts.keys()
                and counts.keys() <= required | {"test_process_peak_rss_bytes"}
                and all(type(n) is int and n >= 0 for n in counts.values())):
            report["failure"] = "invalid_counts"
            return report
        if "test_process_peak_rss_bytes" not in counts:
            report["skipped"].append("test_process_peak_rss")
        report["offline"] = counts
        if (result.returncode == 0 and counts["storage_and_exclusion"] == 1
                and counts["queries"] == counts["search_correct"] == counts["mcp_correct"] == 4
                and counts["missing_events"] == counts["excluded_hits"] == 0):
            report["status"] = "pass"
        else:
            report["failure"] = "test_or_counts_failed"
    except subprocess.TimeoutExpired:
        report["failure"] = "timeout"
    except (ValueError, OSError, subprocess.CalledProcessError):
        report["failure"] = "runner_error"
    return report


if __name__ == "__main__":
    if len(sys.argv) != 1:
        sys.exit("Usage: scripts/verify-workday.py")
    summary = run()
    print(json.dumps(summary, sort_keys=True))
    sys.exit(0 if summary["status"] == "pass" else 1)
