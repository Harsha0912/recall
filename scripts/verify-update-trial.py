import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys


PREFIX = "UPDATE_TRIAL_V1 "
TEST = "updateTrialReopensAfterEachAction"


def unique_fields(pairs):
    row = dict(pairs)
    if len(row) != len(pairs):
        raise ValueError
    return row


def evidence(output):
    rows = {}
    for line in output.splitlines():
        if not line.startswith("UPDATE_TRIAL"):
            continue
        if not line.startswith(PREFIX):
            raise ValueError
        row = json.loads(line[len(PREFIX):], object_pairs_hook=unique_fields)
        if not isinstance(row, dict) or type(row.get("rolledBack")) is not bool:
            raise ValueError
        trigger, rollback = row.get("trigger"), row["rolledBack"]
        if trigger not in ("manual", "daily") or (trigger, rollback) in rows:
            raise ValueError
        gap = 9 if rollback else 4
        expected = {
            "trigger": trigger, "rolledBack": rollback, "searchPassed": not rollback,
            "installedVersion": "2", "installedRevision": "a" * 40,
            "candidateVersion": "3", "candidateRevision": "b" * 40,
            "previousStart": "2027-01-15T08:00:00Z",
            "protectedAt": "2027-01-16T07:59:59Z",
            "eligibleAt": "2027-01-16T08:00:00Z",
            "lastCapture": "2027-01-16T08:00:00Z",
            "gapSeconds": gap, "nextStart": f"2027-01-16T08:00:0{gap}Z",
            "nextVersion": "2" if rollback else "3",
            "nextRevision": ("a" if rollback else "b") * 40,
        }
        if row.keys() != expected.keys() or any(
            type(row[k]) is not type(value) or row[k] != value for k, value in expected.items()
        ):
            raise ValueError
        rows[trigger, rollback] = row
    summaries = [line for line in output.splitlines() if "Test run with" in line]
    if len(rows) != 4 or len(summaries) != 1 or "no matching test" in output.lower():
        raise ValueError
    if not re.fullmatch(
        r"(?:[✔✓\U0010005b] )?Test run with 1 test(?: in 0 suites)? passed after "
        r"[0-9]+(?:\.[0-9]+)? seconds?\.",
        summaries[0],
    ):
        raise ValueError
    return [rows[key] for key in sorted(rows)]


def run():
    report = {
        "fixture": "generated disposable bundles and synthetic UTC clock",
        "status": "fail",
        "skipped": {
            "liveUpdate": "No UI, scheduler, download, signing or installation in this trial",
            "liveHealth": "Launch, capture, search and MCP use simulated observations",
        },
    }
    try:
        with subprocess.Popen(
            ["taskpolicy", "-b", "nice", "-n", "10", "swift", "test", "-j", "6",
             "--skip-update", "--disable-automatic-resolution", "--filter", TEST],
            cwd=Path(__file__).resolve().parents[1],
            env=dict(os.environ, RECALL_UPDATE_TRIAL="generated-v1"),
            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            text=True, errors="replace", start_new_session=True,
        ) as result:
            try:
                output, _ = result.communicate(timeout=1800)
            except (subprocess.TimeoutExpired, KeyboardInterrupt) as reason:
                try:
                    os.killpg(result.pid, signal.SIGTERM)
                    result.communicate(timeout=10)
                except (subprocess.TimeoutExpired, KeyboardInterrupt):
                    try:
                        os.killpg(result.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                except ProcessLookupError:
                    pass
                if isinstance(reason, KeyboardInterrupt):
                    raise
                report["failure"] = "timeout"
                return report
        if result.returncode:
            report["failure"] = "test_failed"
        else:
            report["scenarios"] = evidence(output)
            report["status"] = "pass"
    except (ValueError, RecursionError):
        report["failure"] = "missing_or_invalid_evidence"
    except OSError:
        report["failure"] = "runner_error"
    return report


if __name__ == "__main__":
    if sys.argv[1:]:
        sys.exit("Usage: python3 scripts/verify-update-trial.py")
    summary = run()
    print(json.dumps(summary, sort_keys=True))
    sys.exit(0 if summary["status"] == "pass" else 1)
