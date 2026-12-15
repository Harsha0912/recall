import argparse
import hashlib
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
TRIALS = ("silence", "ambient", "music", "paired", "echo", "pause", "restart", "exclusion", "broken", "leaked")
ROUTES = {"mic": [0, 1, 2, 3], "system": [4, 5, 6, 7]}
TILES = [8, 9, 10, 11]


def ordered(reference, observed):
    scores = [0] * (len(reference) + 1)
    for token in observed:
        previous = scores.copy()
        for j, target in enumerate(reference, 1):
            scores[j] = (previous[j - 1] + 1 if token == target
                         else max(previous[j], scores[j - 1]))
    return scores[-1]


def score(row):
    scenario, route = row["scenario"], row["route"]
    expected = ROUTES[route]
    if scenario in ("silence", "ambient", "leaked"):
        expected = []
    if scenario == "music":
        expected = TILES if route == "system" else []
    observed = row["slots"]
    foreign = ROUTES["system" if route == "mic" else "mic"]
    delay = row.get("firstMS")
    metrics = dict(expected=len(expected), retained=ordered(expected, observed),
                   duplicates=len(observed) - len(set(observed)),
                   wrong_route=sum(w in foreign for w in observed),
                   excluded_samples=row["excluded"], unmatched_samples=row["unmatched"],
                   saved_samples=row["samples"], first_retained_ms=delay)
    metrics["pass"] = (
        100 * metrics["retained"] >= 95 * len(expected)
        and not any(metrics[k] for k in ("duplicates", "wrong_route", "excluded_samples",
                                         "unmatched_samples"))
        and row["samples"] == 16000 * len(expected)
        and len(observed) == len(expected)
        and ((delay is None) if not expected else (delay is not None and 0 <= delay <= 1000))
    )
    return metrics


def summarize(rows, negative_control=False, fixture="signal-markers"):
    if any(r["fixture"] != fixture for r in rows):
        raise ValueError("unexpected fixture")
    observations = {(r["scenario"], r["route"]): r for r in rows}
    expected = [(trial, route) for trial in TRIALS for route in ROUTES]
    if len(observations) != len(rows) or set(observations) != set(expected):
        raise ValueError("missing, duplicate or unexpected observations")
    inputs = hashlib.sha256()
    cases = {}
    for key in expected:
        row = observations[key]
        inputs.update(row["digest"].encode("ascii"))
        cases[".".join(key)] = score(row)
    control = cases["broken.mic"]
    rejected = (not control["pass"] and control["wrong_route"] == 1
                and control["retained"] == 3 and control["saved_samples"] == 64000
                and not control["excluded_samples"] and not control["unmatched_samples"]
                and control["first_retained_ms"] == 0 and cases["broken.system"]["pass"])
    for route in ROUTES:
        leak = cases["leaked." + route]
        rejected = rejected and not leak["pass"] and leak["excluded_samples"] == leak["saved_samples"] == 32000
    passed = all(case["pass"] for name, case in cases.items()
                 if negative_control or name not in ("broken.mic", "leaked.mic", "leaked.system"))
    if not negative_control:
        passed = passed and rejected
    return {"measurement": "saved-slot-pcm-v2", "fixture": fixture, "inputs": inputs.hexdigest(),
            "control_rejected": rejected, "cases": cases, "pass": passed}


def compare(current, baseline):
    if (any(current[k] != baseline[k] for k in ("measurement", "fixture", "inputs"))
            or not isinstance(baseline["cases"], dict) or current["cases"].keys() != baseline["cases"].keys()):
        raise ValueError("baseline differs from replay")
    delta = {"elapsed_s": round(current["elapsed_s"] - baseline["elapsed_s"], 3)}
    for name, case in current["cases"].items():
        prior = baseline["cases"][name]
        if not isinstance(prior, dict) or any(
                v is not None and not isinstance(v, int) for v in prior.values()):
            raise ValueError("invalid comparison")
        changes = {}
        for k, value in case.items():
            if value != prior[k]:
                changes[k] = (value - prior[k] if None not in (value, prior[k])
                              else [prior[k], value])
        if changes:
            delta[name] = changes
    return delta


def run(negative_control, directory):
    start = time.monotonic()
    command = ["taskpolicy", "-b", "nice", "-n", "10", "swift", "test",
               "--disable-automatic-resolution", "-j", "6", "--filter", "pairedSyntheticAudioReplay"]
    env = {k: v for k, v in os.environ.items() if not k.startswith("RECALL_")}
    env["RECALL_PAIRED_REPLAY"] = "1"
    fixture = "signal-markers"
    if directory is not None:
        if not directory.is_absolute():
            raise ValueError("absolute fixture directory required")
        env["RECALL_PAIRED_FIXTURE_DIR"] = str(directory)
        fixture = "elevenlabs-reference-slots"
    with subprocess.Popen(command, cwd=ROOT, env=env, start_new_session=True,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as process:
        try:
            output, _ = process.communicate(timeout=900)
        except (subprocess.TimeoutExpired, KeyboardInterrupt):
            os.killpg(process.pid, signal.SIGKILL)
            raise
        if process.returncode:
            raise RuntimeError("replay failed")
    rows = [json.loads(line[7:]) for line in output.splitlines() if line.startswith(b"REPLAY ")]
    report = summarize(rows, negative_control, fixture)
    report["elapsed_s"] = round(time.monotonic() - start, 3)
    report["revision"] = subprocess.check_output(
        ["git", "rev-parse", "HEAD"], cwd=ROOT, timeout=5, stderr=subprocess.DEVNULL
    ).decode("ascii").strip()
    return report


def main():
    parser = argparse.ArgumentParser(description=(
        "Compare exact PCM slots in saved chunks. Defaults to non-speech signal markers. "
        "Measures retained media timestamps, not wall-clock delivery, hardware, Silero or ASR."))
    parser.add_argument("--elevenlabs-dir", type=Path,
                        help="Absolute private directory with the approved included.wav and allowed.wav. "
                             "Scores four 750 ms reference slots per clip, not word boundaries.")
    parser.add_argument("--baseline", type=Path, help="JSON from a previous run with identical inputs")
    parser.add_argument("--negative-control", action="store_true",
                        help="Score the deliberate wrong-route and exclusion failures as normal trials, expecting exit 1")
    args = parser.parse_args()
    try:
        baseline = json.loads(args.baseline.read_text()) if args.baseline else None
        report = run(args.negative_control, args.elevenlabs_dir)
        if args.baseline:
            report["delta"] = compare(report, baseline)
    except (OSError, ValueError, KeyError, TypeError, RuntimeError, subprocess.SubprocessError) as error:
        print(json.dumps({"pass": False, "error": type(error).__name__}))
        return 2
    print(json.dumps(report, indent=2, sort_keys=True))
    return 0 if report["pass"] else 1


if __name__ == "__main__":
    sys.exit(main())
