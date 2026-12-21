#!/usr/bin/python3 -IB
import argparse
import json
import os
from pathlib import Path
import re
import select
import signal
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))

from lab_cases import DRIVERS, IDS, SEARCH_CONTROLS, SEARCH_TOTALS, expected
from lab_evidence import (
    EXITS, Inconclusive, controls, document, driver_run, meeting_score, require, restore_score,
    search_score, status, swift_report, swift_results, witness,
)


SOURCES = {
    "onboarding": ("Tests/RecallAppTests/OnboardingGuidanceTests.swift",
                   "Tests/RecallAppTests/FirstSearchCheckTests.swift",
                   "Tests/RecallAppTests/InitialCaptureGuardTests.swift"),
    "search": ("Tests/RecallAppTests/SearchMemoryTests.swift", "scripts/score_search_memory.py",
               "scripts/test_score_search_memory.py", "bench/search-memory/base.json",
               "bench/search-memory/held.json"),
    "meeting": ("scripts/meeting_lab.py", "scripts/meeting_lab_controls.py",
                "scripts/meeting_lab_score.py", "Tests/RecallAppTests/MeetingLabTests.swift"),
    "reliability": ("Tests/RecallStorageTests/OfflineReliabilityTests.swift",),
    "replay": ("Tests/RecallAppTests/TimelineOpeningTests.swift",
               "Tests/RecallAppTests/TimelineZoomTests.swift",
               "Tests/RecallAppTests/TimelinePlayerTests.swift",
               "Tests/RecallAppTests/TimelineSelectionTests.swift",
               "Tests/RecallAppTests/SearchTimelineSafetyTests.swift",
               "Tests/RecallAppTests/SearchRangeTimelineTests.swift"),
}
LIMIT = 8 * 1024 * 1024
BASE_ENV = {
    "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8", "NO_COLOR": "1",
    "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "GIT_NO_LAZY_FETCH": "1",
    "GIT_ALLOW_PROTOCOL": "file", "GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0",
    "SWIFTPM_MAXIMUM_CONCURRENT_OPERATIONS": "6",
}


def elapsed(start):
    return round((time.monotonic() - start) * 1000)


def invoke(command, env, timeout, data=b""):
    deadline = time.monotonic() + timeout
    with tempfile.TemporaryFile(dir=env.get("TMPDIR")) as source:
        source.write(data)
        source.seek(0)
        with subprocess.Popen(command, cwd=ROOT, env=env, stdin=source, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, start_new_session=True) as child:
            output = bytearray()
            try:
                while True:
                    remaining = deadline - time.monotonic()
                    require(remaining > 0 and select.select([child.stdout], [], [], remaining)[0],
                            "command timed out")
                    chunk = os.read(child.stdout.fileno(), 65536)
                    if not chunk:
                        break
                    output.extend(chunk)
                    require(len(output) <= LIMIT, "output limit exceeded")
                child.wait(timeout=max(0, deadline - time.monotonic()))
            except BaseException:
                try:
                    os.killpg(child.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                raise
    return child.returncode, output.decode("utf-8")


def snapshot():
    def git(*args):
        code, out = invoke(["/usr/bin/git", "-c", "core.fsmonitor=false", *args], BASE_ENV, 15)
        require(not code, "Git checkout unavailable")
        return out.strip()

    ids = git("rev-parse", "HEAD", "HEAD^{tree}").splitlines()
    require(len(ids) == 2 and all(re.fullmatch("[0-9a-f]{40}", x) for x in ids),
            "missing revision or tree")
    return {"revision": ids[0], "tree": ids[1], "clean": not git("status", "--porcelain")}


def offline(temp):
    env = dict(BASE_ENV, TMPDIR=str(temp) + "/", HOME=str(temp), CFFIXED_USER_HOME=str(temp))
    writable = [temp, ROOT / ".build"]
    for name in ("DARWIN_USER_TEMP_DIR", "DARWIN_USER_CACHE_DIR"):
        code, result = invoke(["/usr/bin/getconf", name], env, 10)
        path = Path(result.strip())
        require(not code and str(path.resolve()).startswith("/private/var/folders/"),
                "compiler scratch space unavailable")
        writable.append(path.resolve())
    paths = "".join(f"(subpath {json.dumps(str(p), ensure_ascii=False)})" for p in writable)
    parents = "".join(f"(literal {json.dumps(str(p), ensure_ascii=False)})"
                      for p in ROOT.parents if p != Path("/"))
    profile = (
        '(version 1)(allow default)(deny network-outbound (remote ip "*:*"))'
        '(deny network-inbound (local ip "*:*"))(deny device-camera device-microphone appleevent-send)'
        '(deny mach-lookup (global-name "com.apple.securityd") (global-name "com.apple.securityd.xpc"))'
        f'(deny file-write*)(allow file-write* (literal "/dev/null"){paths})'
        f'(deny file-read* (subpath "/Users"))(allow file-read-metadata {parents})'
        f'(allow file-read* (subpath {json.dumps(str(ROOT), ensure_ascii=False)}))'
    )
    return ["/usr/bin/sandbox-exec", "-p", profile], env


def swift_command(tests):
    require(tests and tests.keys() <= IDS.keys(), "empty or unknown test selection")
    names = "|".join(re.escape(IDS[name]) for name in sorted(tests))
    return ["/usr/bin/swift", "test", "--disable-sandbox", "--disable-index-store",
            "--force-resolved-versions", "--disable-xctest",
            "--skip-update", "-j", "6", "--no-parallel", "--filter", "^(" + names + ")(/|$)"]


def unavailable(reason):
    return {"status": "inconclusive", "reason": reason}


def problem(exc):
    if isinstance(exc, Inconclusive):
        return str(exc)
    if isinstance(exc, subprocess.TimeoutExpired):
        return "command timed out"
    return "could not run command or read evidence"


ERRORS = (Inconclusive, OSError, subprocess.SubprocessError, ValueError, OverflowError)


def score(lab, output, prefix, env):
    owned = driver_run(output, DRIVERS[lab])
    if lab == "reliability":
        witness(output, "RELIABILITY")
        return restore_score(witness(owned, "RELIABILITY"))
    if lab == "meeting":
        witness(output, "MEETING_LAB", "_RESULT")
        return meeting_score(owned)
    witness(output, "SEARCH_MEMORY")
    line = witness(owned, "SEARCH_MEMORY")
    data = document(line)
    require(data.get("split") == "base" and type(data.get("rows")) is list
            and len(data["rows"]) == sum(SEARCH_TOTALS.values()), "wrong search fixture or row count")
    python = prefix + ["/usr/bin/python3", "-IB"]
    code, raw = invoke(python + ["scripts/test_score_search_memory.py", "-v"], env, 60)
    checks = re.findall(r"^(test_\w+) \([^\n]+\) \.\.\. ok$", raw, re.MULTILINE)
    require(not code and sorted(checks) == sorted(SEARCH_CONTROLS)
            and re.search(rf"Ran {len(SEARCH_CONTROLS)} tests in [\d.]+s\n\nOK\s*$", raw),
            "missing or failed search controls")
    code, raw = invoke(python + ["scripts/score_search_memory.py"],
                       env, 60, ("SEARCH_MEMORY_V1 " + line + "\n").encode())
    return dict(search_score(code, document(raw)), controls=checks)


def swift_labs(labs, report, prefix, env):
    started = time.monotonic()
    tests = expected(labs)
    batch = report["swift_batch"] = {
        "labs": labs, "expected_cases": sum(tests.values()),
        "selected": sorted(IDS[name] for name in tests),
    }
    try:
        code, output = invoke(prefix + swift_command(tests), env, 1800)
        batch["exit"] = code
        results = swift_results(code, output, tests)
        batch["observed_cases"] = sum(item[0] for item in results.values())
    except ERRORS as exc:
        for lab in labs:
            report["labs"][lab] = unavailable(problem(exc))
        return
    finally:
        batch["duration_ms"] = elapsed(started)
    for lab in labs:
        measurement = None
        if lab in DRIVERS and DRIVERS[lab] in results and results[DRIVERS[lab]][0] == 1:
            grading_start = time.monotonic()
            try:
                measurement = score(lab, output, prefix, env)
            except ERRORS as exc:
                measurement = unavailable(problem(exc))
            measurement["grading_ms"] = elapsed(grading_start)
        report["labs"][lab] = swift_report(lab, results, measurement)


def execute(labs, report, temp):
    results = report["labs"]
    ready = []
    for lab in labs:
        if all((ROOT / name).is_file() for name in SOURCES[lab]):
            ready.append(lab)
        else:
            results[lab] = unavailable("lab sources missing")
    if not ready:
        return
    require(sys.platform == "darwin" and os.uname().machine == "arm64", "Apple silicon Mac required")
    build = ROOT / ".build"
    require(not build.is_symlink() and (build / "workspace-state.json").is_file()
            and all((build / d).is_dir() for d in ("checkouts", "artifacts")),
            "prepare pinned Swift packages offline")
    prefix, env = offline(temp)
    code, version = invoke(prefix + ["/usr/bin/swift", "--version"], env, 30)
    match = re.search(r"Swift version ([0-9.]+)", version)
    require(not code and match, "Swift toolchain unavailable")
    report["environment"]["swift"] = match[1]
    swift_labs(ready, report, prefix, env)


def run(scope):
    start = time.monotonic()
    folder = None
    labs = list(SOURCES) if scope == "all" else [scope]
    report = {
        "schema_version": 1, "scope": scope, "labs": {}, "reused_results": False,
        "source_verified": False,
        "environment": {"os": sys.platform, "kernel": os.uname().release,
                        "arch": os.uname().machine, "python": sys.version.split()[0]},
        "preconditions": ["clean Git checkout", "Apple silicon", "pinned Swift packages on disk"],
        "inputs": "generated fixtures, temporary profiles and in-memory keys",
        "excluded": ["live permissions and devices", "installed clients and accounts",
                     "real services", "clean-device recovery", "release readiness"],
        "cleanup": "no temporary directory created",
    }
    try:
        before = snapshot()
        report.update(before)
        require(before["clean"], "working tree has changes")
        report["controls"] = controls()
        with tempfile.TemporaryDirectory(prefix="recall-labs-") as folder:
            report["cleanup"] = "temporary directory removal unconfirmed"
            execute(labs, report, Path(folder).resolve())
        require(snapshot() == before, "source changed during run")
        report["source_verified"] = True
    except ERRORS as exc:
        report["reason"] = problem(exc)
    if folder and not os.path.lexists(folder):
        report["cleanup"] = "temporary directory removed"
    for lab in labs:
        report["labs"].setdefault(lab, unavailable(report.get("reason", "lab did not run")))
        result = report["labs"][lab]
        if not report["source_verified"] and result["status"] != "inconclusive":
            result["unverified_status"] = result["status"]
            result.update(unavailable(report["reason"]))
    outcomes = [result["status"] for result in report["labs"].values()]
    if "reason" in report:
        outcomes.append("inconclusive")
    report.update(status=status(outcomes), duration_ms=elapsed(start))
    return report


def interrupted(signum, frame):
    raise Inconclusive("interrupted")


if __name__ == "__main__":
    for event in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(event, interrupted)
    parser = argparse.ArgumentParser(description="Check generated Recall journeys offline.")
    parser.add_argument("scope", nargs="?", choices=["all", *SOURCES], default="all")
    args = parser.parse_args()
    result = run(args.scope)
    print(json.dumps(result, sort_keys=True, allow_nan=False))
    sys.exit(EXITS[result["status"]])
