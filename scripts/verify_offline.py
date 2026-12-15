import argparse
from collections import Counter
import hashlib
import json
import math
import os
from pathlib import Path
import re
import runpy
import signal
import subprocess
import sys
import tempfile
import time

SCRIPTS = Path(__file__).resolve().parent
ROOT = SCRIPTS.parent
sys.path.insert(0, str(SCRIPTS))

import check_mcp_cost
import score_search_day
import verify_audio_replay

WORKDAY = runpy.run_path(str(SCRIPTS / "verify-workday.py"))
FAST = (
    "syntheticWorkday", "syntheticSearchDay", "messageEvidenceInInitializeTimelineAndStandup",
    "timedScreenRulesHideMergedRowsBeforeRankingWithoutHidingSpeech",
    "timedScreenRulesCheckCaptureTimeAsWellAsLinkedMomentAndPinTime",
)
EXTRA = (
    "pairedSyntheticAudioReplay", "syntheticMCPContextCost", "syntheticMCPFindingCost",
    "syntheticMCPDefaultSearchCost", "timedHideReloadsAllExistingReaders",
)
FLAGS = ("PAIRED_REPLAY", "CONTEXT_COST", "FINDING_COST", "DEFAULT_SEARCH_COST")
KEY = (score_search_day.FIXTURE / "truth.json").resolve()
PROFILE = ('(version 1)(allow default)(deny network-outbound (remote ip "*:*"))'
           '(allow network-outbound (remote ip "localhost:*"))'
           f'(deny file-read-data (literal {json.dumps(str(KEY), ensure_ascii=False)}))')


def child_profile():
    cache = Path.home() / "Library" / "Caches"
    writable = [Path("/tmp"), cache / "org.swift.swiftpm", cache / "clang",
                cache / "org.llvm.clang"]
    if sys.platform == "darwin":
        for key in ("DARWIN_USER_TEMP_DIR", "DARWIN_USER_CACHE_DIR"):
            value = subprocess.check_output(["/usr/bin/getconf", key], text=True).strip()
            if not Path(value).is_absolute() or Path(value).resolve() == Path("/"):
                raise ValueError
            writable.append(Path(value))
    paths = "".join(f'(subpath {json.dumps(str(p.resolve()), ensure_ascii=False)})' for p in writable)
    checkout = json.dumps(str(ROOT), ensure_ascii=False)
    build = json.dumps(str(ROOT / ".build"), ensure_ascii=False)
    return (PROFILE + f'(deny file-write*)(allow file-write* (literal "/dev/null"){paths})'
            f'(deny file-write* (subpath {checkout}))(allow file-write* (subpath {build}))')


def invoke(command, env, timeout, data=b""):
    with tempfile.TemporaryFile() as log, subprocess.Popen(
        ["/usr/bin/sandbox-exec", "-p", child_profile(), *command], cwd=ROOT, env=env,
        stdin=subprocess.PIPE, stdout=log, start_new_session=True,
        stderr=subprocess.DEVNULL if data else subprocess.STDOUT,
    ) as child:
        try:
            child.communicate(data, timeout=timeout)
        except (subprocess.TimeoutExpired, KeyboardInterrupt):
            try:
                os.killpg(child.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            raise
        if log.tell() > 32 * 1024 * 1024:
            raise ValueError
        log.seek(0)
        return child.returncode, log.read()


def controls(name, env):
    code, raw = invoke([sys.executable, "-IB", "-m", "unittest", "discover", "-s", "scripts",
                        "-p", "test_" + name + ".py"], env, 60)
    result = re.search(rb"Ran ([1-9][0-9]*) tests? in [^\n]+\n\nOK\s*$", raw)
    if code or not result:
        raise ValueError
    return int(result[1])


def swift(split, tests, env):
    command = ["taskpolicy", "-b", "nice", "-n", "10", "swift", "test",
               "--disable-sandbox", "--disable-automatic-resolution", "--skip-update",
               "-j", "6", "--no-parallel",
               "--filter", "|".join(tests)]
    code, raw = invoke(command, dict(env, RECALL_SEARCH_DAY=split), 1800)
    output = raw.decode("utf-8", errors="replace")
    passed = re.findall(r"Test (\w+)\([^)\n]*\)(?: with (\d+) test cases?)? passed after ", output)
    expected = [(name, "2" if name == "timedHideReloadsAllExistingReaders" else "") for name in tests]
    if code or sorted(passed) != sorted(expected) or "SEARCH_MODEL " in output:
        raise ValueError
    return output


def tagged(output, prefix):
    return [line for line in output.splitlines() if line.startswith(prefix + " ")]


def retrieval(output, split):
    data = "\n".join(tagged(output, "SEARCH_DAY")).encode()
    scores = score_search_day.paired(data, split)
    if type(scores["retrieval_pass"]) is not bool:
        raise ValueError
    for path in ("panel", "mcp"):
        row = scores[path]
        if (type(row["retrieval_pass"]) is not bool or row["split"] != split
                or not row["ranks"] or row["positive"] != len(row["ranks"]) or not row["negatives"]
                or (scores["retrieval_pass"] and row["retrieval_pass"] is not True)):
            raise ValueError
    return scores


CACHE_ONLY = """
import runpy
import sys
import tiktoken.load

def unavailable(*args, **kwargs):
    raise ValueError("Tokenizer cache miss")

tiktoken.load.read_file = unavailable
sys.path.insert(0, "scripts")
runpy.run_path(sys.argv[1], run_name="__main__")
"""


SIZES = check_mcp_cost.SIZES
SAMPLES = {
    "MCP_SAMPLE": dict.fromkeys(SIZES, 3 + 5 * 5),
    "FINDING_SAMPLE": dict.fromkeys(SIZES, 6 + 9 + 5 * (5 + 5)),
    "MCP_DEFAULT_SAMPLE": {**dict.fromkeys(SIZES, 2 * 5 * 5), 2075: 2 * 5 * 3},
}


def samples(output, prefix):
    lines = tagged(output, prefix)
    counts = Counter()
    for line in lines:
        sample = json.loads(line.split(" ", 1)[1], object_pairs_hook=score_search_day.unique)
        if type(sample["rows"]) is not int or type(sample["nanos"]) is not int or sample["nanos"] <= 0:
            raise ValueError
        counts[sample["rows"]] += 1
    if counts != SAMPLES[prefix]:
        raise ValueError
    return "\n".join(lines).encode()


def distribution(values, zero=False):
    if not isinstance(values, dict) or any(type(values.get(k)) is not int for k in ("low", "p95", "high")):
        raise ValueError
    ordered = [values.get(k) for k in ("low", "median", "p95", "high")]
    if (any(type(n) not in (int, float) or not math.isfinite(n) for n in ordered)
            or sorted(ordered) != ordered or (any(ordered) if zero else ordered[0] <= 0)):
        raise ValueError


def validate_tokens(sessions, previews):
    notices = check_mcp_cost.check(sessions)
    for row in sessions:
        control = row["mode"] == "none"
        for field in ("rows", "schema", "instructions", "briefing", "success", "duplicates", "hits"):
            if type(row[field]) is not int or row[field] < 0:
                raise ValueError
        if not control and (not row["instructions"] or not row["hits"]):
            raise ValueError
        if row["mode"] == "json" and not row["briefing"]:
            raise ValueError
        distribution(row["incremental"], zero=control)
        distribution(row["session"])
    if [r["rows"] for r in previews] != [*SIZES, 2075]:
        raise ValueError
    for row in previews:
        group, cases = ("stress", 3) if row["rows"] == 2075 else ("quality", 5)
        expected = dict(rounds=5, calls=5 * cases, within_budget=5 * cases, success=cases, cases=cases)
        if (type(row["rows"]) is not int or row["group"] != group or row["mode"] != "default-json"
                or type(row["hits"]) is not int or row["hits"] <= 0
                or type(row["duplicates"]) is not int or not 0 <= row["duplicates"] < .05 * row["hits"]
                or row["flags"] != []
                or any(type(row[k]) is not int or row[k] != v for k, v in expected.items())):
            raise ValueError
        for kind in ("default", "limit20"):
            for key in ("input", "output", "total"):
                distribution(row[kind][key])
        if row["default"]["total"]["high"] > 500:
            raise ValueError
    return notices


def costs(output, env):
    def grade(script, prefix):
        data = samples(output, prefix)
        code, raw = invoke([sys.executable, "-IB", "-c", CACHE_ONLY, str(SCRIPTS / script)],
                           env, 90, data)
        if code:
            raise ValueError
        return [json.loads(line, object_pairs_hook=score_search_day.unique)
                for line in raw.splitlines()]

    sessions = grade("mcp_context_cost.py", "MCP_SAMPLE")
    findings = grade("mcp_finding_cost.py", "FINDING_SAMPLE")
    if len(sessions) != 6 or len(findings) != 3 or any(r["mode"] != "findings" for r in findings):
        raise ValueError
    sessions += findings
    previews = grade("mcp_default_search_cost.py", "MCP_DEFAULT_SAMPLE")
    notices = validate_tokens(sessions, previews)
    return dict(encoding="o200k_base", notices=notices, sessions=[
        {k: r[k] for k in ("rows", "mode", "schema", "instructions", "briefing",
                            "incremental", "session", "success", "duplicates")}
        for r in sessions
    ], previews=[{k: r[k] for k in ("rows", "group", "default", "calls", "within_budget")}
                 for r in previews])


def snapshot(full):
    git = WORKDAY["git"]
    rev = git("rev-parse", "HEAD")
    dirty = bool(git("status", "--porcelain", "-z"))
    names = ["day", "requests", "truth"] + (["held"] if full else [])
    hashes = {n: hashlib.sha256((score_search_day.FIXTURE / (n + ".json")).read_bytes()).hexdigest()
              for n in names}
    return dict(revision=rev, dirty=dirty, fixture_sha256=hashes)


def run(full):
    start = time.monotonic()
    report = dict(status="fail", suite="full" if full else "fast", mode="keyword",
                  synthetic=True, models="disabled", skipped=["live_capture", "asr", "gui",
                  "model_answers", "hybrid", "hardware", "playback"], timings_s={})
    if not full:
        report["skipped"].extend(["held", "pcm_replay", "tokens"])
    stage = "revision"
    try:
        before = snapshot(full)
        report.update(before)
        if full and before["dirty"]:
            raise ValueError
        env = {k: v for k, v in os.environ.items() if not k.startswith("RECALL_")}
        env.update(TZ="UTC", NO_COLOR="1", GIT_ALLOW_PROTOCOL="file")
        if full:
            env.update({"RECALL_" + key: "1" for key in FLAGS})
        stage = "grader_controls"
        report["grader_tests"] = {"message_evidence": controls("mcp_message_evidence", env)}
        if full:
            report["grader_tests"]["paired_words"] = controls("verify_audio_words", env)
        tests = FAST + (EXTRA if full else ())
        stage = "base_swift"
        base_start = time.monotonic()
        output = swift("base", tests, env)
        report["timings_s"]["base_swift"] = round(time.monotonic() - base_start, 3)
        report["passed_tests"] = tests
        report["privacy"] = {"timed_storage": "pass",
                             "reader_reload": "pass" if full else "skipped"}
        stage = "base_score"
        report["base"] = retrieval(output, "base")
        stage = "workday"
        day = WORKDAY["evaluate"]({"status": "fail", "skipped": []}, output, 0,
                                  object_pairs_hook=score_search_day.unique)
        if day["status"] != "pass":
            raise ValueError
        report["workday"] = dict(fixture="workday-v1", transcript_input="fixed", **day["offline"])
        report["skipped"].extend(day["skipped"])
        if full:
            stage = "pcm_replay"
            rows = [json.loads(line[7:], object_pairs_hook=score_search_day.unique)
                    for line in tagged(output, "REPLAY")]
            report["audio"] = verify_audio_replay.summarize(rows)
            stage = "held_swift"
            held_start = time.monotonic()
            held = swift("held", ("syntheticSearchDay",), env)
            report["timings_s"]["held_swift"] = round(time.monotonic() - held_start, 3)
            stage = "held_score"
            report["held"] = retrieval(held, "held")
            stage = "token_scores_or_cache"
            report["tokens"] = costs(output, env)
        stage = "revision_changed"
        if snapshot(full) != before:
            raise ValueError
        stage = "score_failed"
        if report["base"]["retrieval_pass"] is not True or full and (
            report["held"]["retrieval_pass"] is not True or report["audio"]["pass"] is not True
        ):
            raise ValueError
        report["status"] = "pass"
    except subprocess.TimeoutExpired:
        report["failure"] = stage + "_timeout"
    except (ValueError, TypeError, KeyError, IndexError, OSError, subprocess.SubprocessError,
            OverflowError, RecursionError):
        report["failure"] = stage
    report["timings_s"]["total"] = round(time.monotonic() - start, 3)
    return report


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("suite", choices=["fast", "full"])
    result = run(parser.parse_args().suite == "full")
    print(json.dumps(result, sort_keys=True, allow_nan=False))
    sys.exit(0 if result["status"] == "pass" else 1)
