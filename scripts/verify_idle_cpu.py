import csv
from datetime import datetime
from decimal import Decimal
import json
from pathlib import Path
import re
import sys


CPU_ROUNDING_PCT = Decimal("0.005")
INTERVAL_ROUNDING_S = Decimal("0.005")
ELAPSED_ROUNDING_S = Decimal("0.05")


def utc(value):
    if not isinstance(value, str) or not re.fullmatch(
        r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:Z|\+00:00)", value
    ):
        raise ValueError
    return datetime.fromisoformat(value.replace("Z", "+00:00"))


def number(value):
    if not re.fullmatch(r"[0-9]{1,9}(?:\.[0-9]{1,2})?", str(value)):
        raise ValueError
    return Decimal(str(value))


def unique_fields(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError
    return result


def check_run(rows, metadata):
    start, end = metadata["start"], metadata["end"]
    if not isinstance(start, dict) or not isinstance(end, dict):
        raise ValueError
    if type(start["interval_s"]) not in (float, int) or type(start["planned_minutes"]) not in (float, int):
        raise ValueError
    cadence = number(start["interval_s"])
    planned = number(start["planned_minutes"]) * 60
    problems = set()
    cores = start.get("cpu_cores")
    if (type(cores) is not int or cores <= 0 or type(end.get("cpu_cores")) is not int
            or end["cpu_cores"] != cores):
        problems.add("unverified_core_count")
        cores = None
    if start["mode"] != "app" or start["stop_reason"] != "finished":
        problems.add("unfinished_or_baseline")
    if (type(start["app_pid"]) is not int or start["app_pid"] <= 0
            or type(end["app_pid"]) is not int or end["app_pid"] != start["app_pid"]
            or start["recall_running"] is not True or end["recall_running"] is not True
            or start["app_version"] != end["app_version"]
            or not re.fullmatch(r"[0-9]+(?:\.[0-9]+)* \(build [0-9]+(?:\.[0-9]+)*\)", start["app_version"])):
        problems.add("unverified_app")
    if not 1 <= cadence <= 10 or not planned:
        problems.add("invalid_schedule")

    first, last = utc(start["time_utc"]), utc(end["time_utc"])
    previous = None
    offsets = []
    builds, modes = set(), set()
    earliest = latest = Decimal(0)
    total = weighted = peak = Decimal(0)
    count = 0
    for count, row in enumerate(rows, 1):
        if None in row or None in row.values():
            raise ValueError
        stamp = utc(row["time_utc"])
        elapsed = number(row["elapsed_s"])
        interval = number(row["interval_s"])
        cpu = number(row["app_cpu_pct_one_core"])
        if cores is not None and cpu > 100 * cores + CPU_ROUNDING_PCT:
            problems.add("cpu_exceeds_capacity")
        if not interval or not re.fullmatch(r"[1-9][0-9]*", row["app_processes"]):
            raise ValueError
        if not first <= stamp <= last or (previous and stamp <= previous):
            problems.add("clock_discontinuity")
        previous = stamp
        offsets.append(Decimal(int((stamp - first).total_seconds())) - elapsed)
        total += interval
        weighted += cpu * interval
        peak = max(peak, cpu)
        earliest = max(earliest + interval - INTERVAL_ROUNDING_S, elapsed - ELAPSED_ROUNDING_S)
        latest = min(latest + interval + INTERVAL_ROUNDING_S, elapsed + ELAPSED_ROUNDING_S)
        if earliest > latest or abs(elapsed - cadence * count) > Decimal("0.5"):
            problems.add("interval_discontinuity")
        if row.get("idle") != "true":
            problems.add("idle_unverified")
        modes.add(row.get("capture_mode"))
        builds.add(row.get("build"))

    if not count:
        raise ValueError
    if (min(offsets) <= -1 or max(offsets) - min(offsets) >= 1
            or max(offsets) > cadence or (last - previous).total_seconds() > cadence):
        problems.add("clock_discontinuity")
    if count * cadence != planned or min(total, elapsed) < max(planned, 180):
        problems.add("incomplete_duration")
    report = {
        "samples": count,
        "duration_s": float(total),
        "elapsed_s": float(elapsed),
        "average_cpu_pct_one_core": float(weighted / total),
        "peak_cpu_pct_one_core": float(peak),
    }
    if len(modes) == 1 and modes <= {"screen-only", "mic+screen"}:
        report["capture_mode"] = modes.pop()
    else:
        problems.add("mode_missing_or_mixed")
    if len(builds) == 1 and re.fullmatch(r"[0-9a-f]{7,40}", next(iter(builds)) or ""):
        report["build"] = builds.pop()
    else:
        problems.add("build_missing_or_mixed")
    if problems:
        report.update(status="incomplete", reasons=sorted(problems))
    elif min(total, elapsed) < 600:
        report.update(status="comparison_only")
    else:
        report.update(status="pass" if weighted < total else "fail")
    return report


def verify(path):
    try:
        metadata = json.loads(path.with_suffix(".json").read_text(encoding="utf-8"),
                              object_pairs_hook=unique_fields)
        with path.open(newline="", encoding="utf-8") as handle:
            rows = csv.DictReader(handle, strict=True)
            if not rows.fieldnames or len(rows.fieldnames) != len(set(rows.fieldnames)):
                raise ValueError
            report = check_run(rows, metadata)
    except (KeyError, ValueError, TypeError, OSError, csv.Error, RecursionError):
        report = {"status": "incomplete", "reasons": ["missing_or_invalid_input"]}
    return dict(report, top_five_stacks="separate_evidence_required")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("Usage: python3 scripts/verify_idle_cpu.py RUN.csv")
    result = verify(Path(sys.argv[1]))
    print(json.dumps(result, sort_keys=True))
    sys.exit(0 if result["status"] == "pass" else 1)
