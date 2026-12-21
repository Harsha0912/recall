import json
import os
from pathlib import Path
import re
import runpy
import subprocess
import sys
import time

SCRIPTS = Path(__file__).resolve().parent
ROOT = SCRIPTS.parent
sys.path.insert(0, str(SCRIPTS))

from meeting_lab_controls import correct, run_controls
from meeting_lab_score import LIMITATIONS, TEST, references, require, score, summarize
from score_search_day import unique

RUNTIME = runpy.run_path(str(SCRIPTS / "verify-screen-images.py"))


def driver(report):
    with RUNTIME["workspace"](report) as scratch:
        for folder in ("tmp", "home"):
            (scratch / folder).mkdir(mode=0o700)
        env = RUNTIME["compiler_environment"](scratch)
        env.update(NO_COLOR="1", TZ="UTC", GIT_ALLOW_PROTOCOL="file",
                   GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_NOSYSTEM="1")
        profile = RUNTIME["swift_profile"](scratch)
        profile += ('(deny network-inbound (local ip "*:*"))'
                    '(deny mach-lookup (global-name "com.apple.securityd")'
                    '(global-name "com.apple.securityd.xpc"))')
        swift = ["/usr/bin/sandbox-exec", "-p", profile, "/usr/bin/swift"]
        version = subprocess.check_output(swift + ["--version"], cwd=ROOT, env=env,
                                          stderr=subprocess.DEVNULL, timeout=30)
        match = re.search(rb"Swift version ([0-9.]+)", version)
        require(match)
        report["swift"] = match[1].decode()
        command = [*swift, "test", "-j", "6", "--disable-sandbox", "--disable-index-store",
                   "--skip-update", "--force-resolved-versions", "--no-parallel",
                   "--filter", "MeetingLabTests/generatedMeetings"]
        with (scratch / "driver.log").open("x+b") as log:
            with RUNTIME["children"].group(report["cleanup"], "swift", command, cwd=ROOT,
                                            env=env, stdin=subprocess.DEVNULL, stdout=log,
                                            stderr=subprocess.STDOUT) as process:
                process.wait(timeout=1800)
            require(log.tell() <= 32 * 1024 * 1024)
            log.seek(0)
            return log.read()


def evaluate(raw, controls):
    require(len(re.findall(rb"Test generatedMeetings\(\) passed after ", raw)) == 1)
    prefix = b"MEETING_LAB_RESULT "
    lines = [line[len(prefix):] for line in raw.splitlines() if line.startswith(prefix)]
    require(len(lines) == 1)
    result = json.loads(lines[0], object_pairs_hook=unique)
    require(result["lab"] == "meeting" and result["schema_version"] == 1
            and result["driver"] == TEST and result["limitations"] == LIMITATIONS
            and result["synthetic"] is True and result["controls"] == controls)
    cases = result["cases"]
    refs = references()
    require([c["name"] for c in cases] == list(refs))
    for case, (name, ref) in zip(cases, refs.items()):
        metrics = case["metrics"]
        elapsed = case["processing_us"]
        require(type(elapsed) is int and elapsed > 0)
        require(type(metrics) is dict and metrics.keys() == score(name, ref, correct(name, ref))["metrics"].keys())
        require(metrics["owner_identification"] == "inconclusive")
        require(all(type(v) is int and v >= 0 for k, v in metrics.items()
                    if k != "owner_identification"))
        require(case == summarize(name, ref, metrics, elapsed))
    status = "fail" if any(c["status"] == "fail" for c in cases) else "pass"
    require(result["status"] == status)
    return cases, status


def run():
    start = time.monotonic()
    report = dict(schema_version=1, lab="meeting", revision=None, tree=None, status="inconclusive",
                  controls=dict(status="inconclusive", count=0, passed=[]),
                  tests=dict(count=0, passed=[]), cases=[], cleanup={}, synthetic=True,
                  limitations=LIMITATIONS)
    stage = "controls"
    try:
        report["controls"] = run_controls()
        stage = "source"
        revision, dirty = RUNTIME["stamp_source"]()
        tree = RUNTIME["git"]("rev-parse", "HEAD^{tree}")
        require(re.fullmatch("[0-9a-f]{40}", tree))
        report.update(revision=revision, tree=tree, dirty=dirty)
        stage = "clean_checkout_required"
        require(not dirty and len(sys.argv) == 1)
        stage = "mac_required"
        require(sys.platform == "darwin" and Path("/usr/bin/sandbox-exec").is_file())
        report.update(darwin=os.uname().release, architecture=os.uname().machine)
        stage = "prepare_dependencies"
        require(RUNTIME["has_dependencies"]())
        stage = "swift_driver"
        raw = driver(report)
        stage = "source_changed"
        require(RUNTIME["stamp_source"]() == (revision, False))
        stage = "invalid_evidence"
        cases, status = evaluate(raw, report["controls"])
        report.update(tests=dict(count=1, passed=[TEST]), cases=cases, status=status)
    except (OSError, ValueError, TypeError, KeyError, IndexError, RecursionError,
            subprocess.SubprocessError, RUNTIME["Hold"]):
        report["reason"] = stage
        if stage == "controls":
            report["controls"]["status"] = "fail"
    report["duration_ms"] = round((time.monotonic() - start) * 1000)
    return report


if __name__ == "__main__":
    result = run()
    print(json.dumps(result, sort_keys=True, allow_nan=False))
    sys.exit({"pass": 0, "fail": 1, "inconclusive": 2}[result["status"]])
