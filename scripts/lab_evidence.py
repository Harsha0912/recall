import json
import re

from lab_cases import (
    DRIVERS, IDS, INPUTS, MEETINGS, MEETING_TEST, SEARCH_EMPTY, SEARCH_SINGLE_HITS, SEARCH_TOTALS,
    SWIFT, expected,
)


EXITS = {"pass": 0, "fail": 1, "inconclusive": 2}


class Inconclusive(Exception):
    pass


def require(condition, reason):
    if not condition:
        raise Inconclusive(reason)


def status(values):
    values = list(values)
    if "fail" in values:
        return "fail"
    return "pass" if values and all(v == "pass" for v in values) else "inconclusive"


def document(raw):
    def unique(pairs):
        row = dict(pairs)
        require(len(row) == len(pairs), "duplicate JSON field")
        return row

    try:
        row = json.loads(raw, object_pairs_hook=unique)
        json.dumps(row, allow_nan=False)
    except (ValueError, RecursionError):
        raise Inconclusive("invalid JSON") from None
    require(type(row) is dict, "expected a JSON object")
    return row


def witness(output, tag, suffix="_V1"):
    rows = [line for line in output.splitlines() if line.lstrip().startswith(tag)]
    require(len(rows) == 1 and rows[0].startswith(tag + suffix + " "), "missing or wrong " + tag)
    return rows[0].split(" ", 1)[1]


def restore_score(raw):
    row = document(raw)
    require(row.keys() == {"sourceLater", "hits", "exact", "later"}
            and all(type(n) is int and 0 <= n <= 20 for n in row.values())
            and row["exact"] <= row["hits"] and row["sourceLater"] == 1,
            "invalid restore fixture")
    passed = row["hits"] == row["exact"] == 1 and row["later"] == 0
    return {"status": "pass" if passed else "fail", "observations": row}


def controls():
    hit = {"sourceLater": 1, "hits": 1, "exact": 1, "later": 0}
    for changes, result in [({}, "pass"), ({"hits": 0, "exact": 0}, "fail"),
                            ({"later": 1}, "fail"), ({"exact": 0}, "fail")]:
        require(restore_score(json.dumps({**hit, **changes}))["status"] == result,
                "restore scoring control failed")
    try:
        restore_score("{}")
    except Inconclusive:
        return ["saved hit and later miss", "lost hit", "later hit", "wrong row", "missing fields"]
    raise Inconclusive("missing restore evidence accepted")


SIGNATURE = r"(\w+\([\w:]*\))"
DURATION = r"([0-9]{1,8}(?:\.[0-9]{1,9})?) seconds?(?: with \d+ issues?)?\."
START = re.compile(r"Test " + SIGNATURE + r" started\.")
SKIP = re.compile(r"Test " + SIGNATURE + r" skipped(?:\.|: .+)")
FAILED = {"failed", "unscored"}
END = re.compile(r"Test " + SIGNATURE + r"(?: with (\d{1,6}) test cases?)? (passed|failed) after " + DURATION)
SUMMARY = re.compile(r"Test run with (\d{1,6}) tests?(?: in \d+ suites?)? (passed|failed) after " + DURATION)
ARGUMENTS = re.compile(r"(?:Test case passing|Passing) ([1-9]\d?) arguments? (.+) to "
                       + SIGNATURE + r"(?: started)?\.", re.DOTALL)
DIAGNOSTIC = re.compile(r" at [^\n]+?:\d+:\d+: (.*)")


def events(output, selected=None):
    lines = output.splitlines()
    i = 0
    while i < len(lines):
        line = re.sub(r"^[^\w\s] ", "", lines[i])
        i += 1
        passing = line.startswith(("Test case passing ", "Passing "))
        issue = re.match(r"Test " + SIGNATURE + r" recorded an issue with \d+ arguments? ", line)
        if passing or issue:
            complete = ARGUMENTS.fullmatch if passing else DIAGNOSTIC.search
            for _ in range(32):
                if complete(line) or i == len(lines) or len(line) >= 8192:
                    break
                if re.match(r"^(?:[^\w\s] )?(?:Test|Suite|Passing) ", lines[i]):
                    break
                line += "\n" + lines[i]
                i += 1
            if not complete(line):
                if passing and selected is not None and not any(name in line for name in selected):
                    continue
                raise Inconclusive("incomplete Swift event")
        yield line


def issue_matches(name, detail, observed):
    count = name.count(":")
    if not count:
        return detail == ""
    prefix = f" with {count} argument" + ("s " if count > 1 else " ")
    if not detail.startswith(prefix):
        return False
    arguments = detail[len(prefix):]
    return arguments in observed and (name not in INPUTS or arguments in INPUTS[name])


def swift_results(code, output, tests, *, other_group=None):
    announced = set()
    results = {}
    cases = {}
    issues = set()
    assertions = set()
    mismatched = set()
    summary = None
    running = False
    run = None
    targets = []
    require(not re.search(r"^(?:warning: )?no matching test", output, re.I | re.M), "no matching tests")
    selected = set(tests).union(other_group) if other_group is not None else None
    for line in events(output, selected):
        if line == "Test run started.":
            require(not running and (summary is None or other_group is None), "duplicate Swift run")
            running = True
            run = set()
        elif line.startswith("Test run with "):
            summary = SUMMARY.fullmatch(line)
            require(running and summary and (summary[2] == "failed" or " issue" not in line),
                    "unexpected Swift summary")
            running = False
            require(run <= results.keys(), "incomplete Swift run")
            if other_group is None:
                failed = any(results[name][1] in FAILED for name in run)
                require(run and int(summary[1]) == len(run) and (summary[2] == "failed") == failed,
                        "unexpected Swift test total")
                targets.append({IDS[name].split(".", 1)[0] if name in IDS else None for name in run})
        elif line.startswith("Test Suite '"):
            continue
        elif line.startswith(("Test case passing ", "Passing ")):
            record = ARGUMENTS.fullmatch(line)
            require(record, "malformed Swift arguments")
            arity, arguments, name = record.groups()
            if other_group is not None and name not in tests:
                require(name not in other_group, "case in wrong Swift group")
                continue
            require(running and name in run and name not in results
                    and int(arity) == name.count(":") and arguments.count(" → ") == int(arity),
                    "unexpected Swift arguments")
            cases.setdefault(name, []).append(arguments)
        elif line.startswith("Test "):
            if other_group is not None:
                target = re.match(r"Test " + SIGNATURE + r" ", line)
                if not target:
                    continue
                require(target[1] not in other_group, "test in wrong Swift group")
                if target[1] not in tests:
                    continue
            begin = START.fullmatch(line)
            skip = SKIP.fullmatch(line)
            end = END.fullmatch(line)
            if begin or skip:
                name = (begin or skip)[1]
                require(running and name in tests and name not in announced, "unexpected test start or skip")
                announced.add(name)
                run.add(name)
                if skip:
                    results[name] = (0, "skipped", 0)
            elif end:
                name, count, outcome, seconds = end.groups()
                require(running and name in run and name not in results, "unexpected test result")
                require(outcome == "failed" or " issue" not in line, "issue on successful Swift test")
                observed = cases.get(name, [])
                if ":" in name:
                    distinct = set(observed)
                    complete = len(observed) == len(distinct) == int(count or 0)
                    total = len(observed) if complete and distinct == INPUTS.get(name, distinct) else 0
                else:
                    total = 1 if count is None else 0
                if name in mismatched:
                    total = 0
                if outcome == "failed" and (name not in assertions or name in mismatched):
                    outcome = "unscored"
                results[name] = (total, outcome, round(float(seconds) * 1000))
            elif " recorded an issue" in line:
                issue = re.match(r"Test " + SIGNATURE + r" recorded an issue", line)
                require(running and issue and issue[1] in run and issue[1] not in results,
                        "unattributed Swift issue")
                name = issue[1]
                issues.add(name)
                diagnostic = DIAGNOSTIC.search(line)
                if not diagnostic:
                    continue
                detail = line[issue.end():diagnostic.start()]
                if not issue_matches(name, detail, cases.get(name, [])):
                    mismatched.add(name)
                elif "NSEvent.keyEvent(" not in diagnostic[1] and re.match(
                        r"(?:Expectation failed|Issue recorded)(?::|$)", diagnostic[1]):
                    assertions.add(name)
            else:
                raise Inconclusive("unrecognized Swift test")
    require(summary and not running and results and announced == results.keys(), "incomplete Swift run")
    if other_group is None:
        named = [target.pop() for target in targets if len(target) == 1 and None not in target]
        require(len(targets) == 1 or len(set(named)) == len(named) == len(targets),
                "repeated, mixed or unknown Swift test target")
    else:
        require(int(summary[1]) >= len(results) and results.keys() == tests.keys()
                and all(results[name][0] == count for name, count in tests.items()),
                "missing or mismatched Swift group tests")
    failed = any(row[1] in FAILED for row in results.values())
    require(code == int(failed) and (other_group is None or (summary[2] == "failed") == failed),
            "Swift summary and exit disagree")
    require(all(results[name][1] in FAILED for name in issues), "unexpected Swift issue")
    return results


def driver_run(output, driver):
    lines = output.splitlines()
    begin = re.compile(r"(?:[^\w\s] )?Test " + re.escape(driver) + r" started\.")
    starts = [i for i, line in enumerate(lines) if begin.fullmatch(line)]
    require(len(starts) == 1, "missing driver start")
    runs = [i for i, line in enumerate(lines) if re.fullmatch(r"(?:[^\w\s] )?Test run started\.", line)]
    first = max((i for i in runs if i < starts[0]), default=None)
    require(first is not None, "driver outside a Swift run")
    last = min((i for i in runs if i > starts[0]), default=len(lines))
    return "\n".join(lines[first:last])


def swift_report(lab, results, measurement=None):
    tests = expected([lab])
    seen = {name: results[name][0] for name in tests if name in results}
    missing = [name for name, count in tests.items() if seen.get(name) != count]
    failed = [name for name in seen if results[name][1] in FAILED]
    skipped = [name for name in seen if results[name][1] == "skipped"]
    unscored = [name for name in failed if results[name][1] == "unscored"]
    outcomes = {name: "inconclusive" if name in missing or name in unscored
                else "fail" if name in failed else "pass" for name in tests}
    if measurement is not None:
        driver = DRIVERS[lab]
        if driver in failed and measurement["status"] == "pass":
            measurement = dict(measurement, status="inconclusive", reason="driver failed despite a passing score")
        outcomes[driver] = measurement["status"]
    groups = {group: status(outcomes[name] for name in members)
              for group, members in SWIFT[lab].items()}
    report = {
        "status": status(groups.values()), "journeys": groups, "test_ids": seen,
        "expected_cases": sum(tests.values()), "observed_cases": sum(seen.values()),
        "failed_tests": failed, "skipped_tests": skipped, "unscored_errors": unscored,
        "missing_or_wrong_count": missing,
        "test_ms": sum(results[name][2] for name in seen),
    }
    if measurement is not None:
        report["score"] = measurement
    return report


def grading_exit(code, row):
    outcome = row.get("status")
    require(outcome in ("pass", "fail") and (code is None or EXITS[outcome] == code),
            "incomplete or conflicting score")
    return outcome


def search_score(code, row, split="base"):
    outcome = grading_exit(code, row)
    paths, failures = row.get("paths"), row.get("failures")
    require(row.get("split") == split and type(paths) is dict and paths.keys() == SEARCH_TOTALS.keys()
            and type(row.get("peak_rss_bytes")) is int and row["peak_rss_bytes"] > 0
            and type(failures) is list and bool(failures) == (outcome == "fail"),
            "invalid search score")
    missed = set()
    for item in failures:
        require(type(item) is dict and item.keys() == {"path", "phase", "id"}
                and item["path"] in tuple(SEARCH_TOTALS) and item["phase"] in ("before", "after")
                and type(item["id"]) is str and (item["id"] == "window" if item["path"] == "mic"
                else re.fullmatch(r"q(0[1-9]|1[0-5])", item["id"])), "unknown search case")
        missed.add((item["path"], item["phase"], item["id"]))
    require(len(missed) == len(failures), "duplicate search case")
    for path, total in SEARCH_TOTALS.items():
        stats = paths[path]
        errors = sum(key[0] == path for key in missed)
        singles, empty = SEARCH_SINGLE_HITS[path], SEARCH_EMPTY[path]
        counts = {"correct", "total", "duplicates", "unknown", "unsafe", "empty", "positives",
                  "first", "top5"}
        require(type(stats) is dict and all(type(stats.get(k)) is int and stats[k] >= 0 for k in counts)
                and stats["total"] == total and stats["correct"] == total - errors
                and stats["positives"] == singles
                and singles - errors <= stats["first"] <= stats["top5"] <= singles
                and empty - errors <= stats["empty"] <= min(empty, stats["correct"])
                and all(re.fullmatch("[a-z0-9_]+", key) and (value is None or type(value) in (float, int))
                        for key, value in stats.items()),
                "invalid search counts")
        if path == "mic":
            for phase, expected_hits in (("before", 0), ("after", 1)):
                hits = stats.get(phase + "_hits")
                require(type(hits) is int and hits >= 0
                        and (hits == expected_hits or (path, phase, "window") in missed),
                        "contradictory transcript window")
        if stats["correct"] == total:
            require(not any(stats[key] for key in ("duplicates", "unknown", "unsafe")),
                    "contradictory search result")
    return {"status": outcome, "split": split, "observed_cases": sum(SEARCH_TOTALS.values()),
            "paths": paths, "failures": failures, "peak_rss_bytes": row["peak_rss_bytes"]}


def meeting_score(output):
    row = document(witness(output, "MEETING_LAB", "_RESULT"))
    try:
        from meeting_lab_controls import run_controls, validate_cases
        from meeting_lab_score import LIMITATIONS, TEST

        checks = run_controls()
        require(type(row.get("schema_version")) is int and row["schema_version"] == 1
                and row.get("driver") == TEST == MEETING_TEST and row.get("lab") == "meeting"
                and row.get("limitations") == LIMITATIONS and row.get("synthetic") is True
                and row.get("controls") == checks and type(row.get("cases")) is list,
                "wrong meeting evidence")
        cases = row["cases"]
        outcome = validate_cases(cases, row["processing_us"])
        require(row.get("status") == outcome, "contradictory meeting score")
    except (ValueError, KeyError, TypeError, ImportError, IndexError, RecursionError, OSError):
        raise Inconclusive("invalid meeting evidence or controls") from None
    mandatory = {"false_me", "missing_audio_ms", "false_owner_claims", "invalid_timing"}
    mandatory.update("positive." + name for name in MEETINGS)
    require(checks["status"] == "pass" and mandatory.issubset(checks["passed"])
            and checks["count"] == len(set(checks["passed"])) == len(checks["passed"])
            and len(cases) == len(MEETINGS), "missing meeting cases or controls")
    results = {}
    for case, (name, (seed, duration, turns)) in zip(cases, MEETINGS.items()):
        require(case["name"] == name and case["seed"] == seed and case["duration_ms"] == duration
                and case["held_out"] is (name == "held") and case["metrics"]["expected_turns"] == turns,
                "wrong meeting fixture")
        results[name] = case
    require(row.get("processing_us") == sum(case["processing_us"] for case in cases),
            "inconsistent meeting timing")
    return {"status": outcome, "controls": checks["passed"], "observed_cases": len(results),
            "expected_cases": len(MEETINGS), "cases": results, "limitations": row["limitations"]}
