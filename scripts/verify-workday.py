#!/usr/bin/env python3
import json
import os
import re
import signal
from pathlib import Path
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[1]
PREFIX = "WORKDAY_V1 "
TRANSCRIPT = "RECALL_WORKDAY_INCLUDED_ASR"
WORDS = [b"saffron", b"canyon", b"velvet", b"cello"] * 2


def git(*args):
    return subprocess.check_output(
        ["git", *args], cwd=ROOT, stderr=subprocess.DEVNULL, text=True, timeout=15
    ).strip()


def evaluate(report, output, exit_code, included=False, object_pairs_hook=None):
    report["test_exit"] = exit_code
    rows = [line[len(PREFIX):] for line in output.splitlines() if line.startswith(PREFIX)]
    if len(rows) != 1:
        report["failure"] = "missing_or_duplicate_fixture_report"
        return report
    counts = json.loads(rows[0], object_pairs_hook=object_pairs_hook)
    required = {
        "queries", "search_correct", "mcp_correct", "missing_events",
        "storage_and_exclusion", "excluded_hits", "elapsed_us", "cpu_us",
    }
    if included:
        required.add("included_asr_words")
    if not (isinstance(counts, dict) and required <= counts.keys()
            and counts.keys() <= required | {"test_process_peak_rss_bytes"}
            and all(type(n) is int and n >= 0 for n in counts.values())):
        report["failure"] = "invalid_counts"
        return report
    if included and counts["included_asr_words"] != len(WORDS):
        report["failure"] = "invalid_counts"
        return report
    if "test_process_peak_rss_bytes" not in counts:
        report["skipped"].append("test_process_peak_rss")
    report["offline"] = counts
    if (exit_code == 0 and counts["storage_and_exclusion"] == 1
            and counts["queries"] == counts["search_correct"] == counts["mcp_correct"] == 4
            and counts["missing_events"] == counts["excluded_hits"] == 0):
        report["status"] = "pass"
    else:
        report["failure"] = "test_or_counts_failed"
    return report


def run(asr_input=None):
    report = {
        "fixture": "workday-v1",
        "status": "fail",
        "skipped": ["live_capture", "live_gaps", "device_resources", "asr", "gui"],
    }
    try:
        env = os.environ.copy()
        env.pop(TRANSCRIPT, None)
        if asr_input is not None:
            line = asr_input.read(129)
            if len(line) > 128 or not re.fullmatch(rb"[A-Za-z ,.]+(?:\r?\n)?", line):
                report["failure"] = "invalid_synthetic_transcript"
                return report
            if re.split(rb"[ ,.]+", line.lower().strip(b" ,.\r\n")) != WORDS:
                report["failure"] = "invalid_synthetic_transcript"
                return report
            env[TRANSCRIPT] = line.decode("ascii").strip()
            report["transcript_input"] = "included_asr_stdin"
        else:
            report["transcript_input"] = "fixed"
        report["revision"] = git("rev-parse", "HEAD")
        report["dirty"] = bool(git("status", "--porcelain", "-z"))
        with subprocess.Popen(
            [
                "taskpolicy", "-b", "nice", "-n", "10", "swift", "test", "-j", "6",
                "--skip-update", "--disable-automatic-resolution", "--filter", "syntheticWorkday",
            ],
            cwd=ROOT,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            start_new_session=True,
            env=env,
            stderr=subprocess.STDOUT,
            text=True,
            errors="replace",
        ) as result:
            try:
                output, _ = result.communicate(timeout=1800)
            except (subprocess.TimeoutExpired, KeyboardInterrupt):
                if result.returncode is None:
                    try:
                        os.killpg(result.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                raise
        return evaluate(report, output, result.returncode, asr_input is not None)
    except subprocess.TimeoutExpired:
        report["failure"] = "timeout"
    except (ValueError, OSError, subprocess.CalledProcessError):
        report["failure"] = "runner_error"
    return report


if __name__ == "__main__":
    if sys.argv[1:] not in ([], ["--included-asr-stdin"]):
        sys.exit("Usage: scripts/verify-workday.py [--included-asr-stdin]")
    summary = run(sys.stdin.buffer if len(sys.argv) > 1 else None)
    print(json.dumps(summary, sort_keys=True))
    sys.exit(0 if summary["status"] == "pass" else 1)
