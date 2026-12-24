import collections
import glob
import json
import os
import platform
import re
import shlex
import subprocess
import sys
import time
import xml.etree.ElementTree as ElementTree

PARTS = ["A", "B", "C", "D"]
EXPECTED = {"main": 4635, "one at a time": 897, "older frames": 6, "app": 1803}
SKIPPED_BEFORE = {"main": 29, "one at a time": 9, "older frames": 0, "app": 10}
SAME = ["tree", "folder", "architecture", "macOS", "Xcode", "Swift"]
SOUND = r"^RecallAudioTests\."
SOUND_1 = "adjopqs"
SOUND_2 = "CLPRehikmnruw"
APP_1 = "ACDHMNUZadfginrst"
LISTED = re.compile(r"\w+Tests\.\S.*")
TOTAL = re.compile(r"^\S+ Test run with (\d+) tests? .*?\b(passed|failed) after ")

Run = collections.namedtuple("Run", "name part group only skip parallel")


def division(groups):
    probes, legacy, app = groups["probes"], groups["legacy"], groups["app"]
    others = f"{probes}|{legacy}"
    return [
        Run("main", "A", "main", None, f"{others}|{app}", True),
        Run("app-1", "B", "app", f"{app}[{APP_1}]", others, False),
        Run("sound-1", "B", "one at a time", f"{SOUND}[{SOUND_1}]", None, False),
        Run("app-2", "C", "app", f"{app}[^{APP_1}]", others, False),
        Run("sound-2", "C", "one at a time", f"{SOUND}[{SOUND_2}]", None, False),
        Run("sound-3", "D", "one at a time", f"{SOUND}[^{SOUND_1}{SOUND_2}]", None, False),
        Run("other", "D", "one at a time", probes, SOUND, False),
        Run("older", "D", "older frames", legacy, None, False),
    ]


def chosen(run, names):
    return [
        name
        for name in names
        if (run.only is None or re.search(run.only, name))
        and not (run.skip and re.search(run.skip, name))
    ]


def division_problems(names, runs, expected):
    problems = [f"Listed twice: {name}" for name, n in collections.Counter(names).items() if n > 1]
    parts = {run.name: chosen(run, names) for run in runs}
    problems += [f"Empty part: {name}" for name, tests in parts.items() if not tests]
    problems += [f"No tests for Mac {part}" for part in PARTS if not any(r.part == part for r in runs)]
    times = collections.Counter(name for tests in parts.values() for name in set(tests))
    problems += [f"In no part: {name}" for name in sorted(set(names)) if times[name] == 0]
    problems += [f"In {n} parts: {name}" for name, n in sorted(times.items()) if n > 1]
    for group, wanted in expected.items():
        found = sum(len(parts[run.name]) for run in runs if run.group == group)
        if found != wanted:
            problems.append(f"{group}: {found} tests listed, {wanted} expected")
    return problems


def difference_problems(built, here):
    return [
        f"{key} differs: built with {built.get(key)!r}, here {here.get(key)!r}"
        for key in SAME
        if not here.get(key) or built.get(key) != here.get(key)
    ]


def run_problems(name, wanted, result):
    problems = []
    if result["code"] != 0:
        problems.append(f"{name} ended with {result['code']}")
    if result["ends"] != ["passed"]:
        problems.append(f"{name} has no single line saying its tests passed")
    if result["counted"] != len(wanted) or not wanted:
        problems.append(f"{name} ran {result['counted']} tests, {len(wanted)} were planned")
    planned, ran = collections.Counter(wanted), collections.Counter(result["names"])
    problems += [f"{name} didn't run {test}" for test in sorted((planned - ran).keys())]
    problems += [f"{name} ran {test} too often or by mistake" for test in sorted((ran - planned).keys())]
    if result["failed"]:
        problems.append(f"{name} has {result['failed']} failed tests")
    return problems


def final_problems(built, parts, runs, expected, results):
    problems = [f"{job}: {result}" for job, result in results.items() if result != "success"]
    names = built.get("names", [])
    if not names:
        return problems + ["The list of all tests is missing"]
    problems += division_problems(names, runs, expected)
    ran, counted = collections.Counter(), 0
    for part in PARTS:
        found = parts.get(part)
        if found is None:
            problems.append(f"Mac {part} left no result")
            continue
        problems += [f"Mac {part}: {p}" for p in difference_problems(built["versions"], found["versions"])]
        planned = {run.name: chosen(run, names) for run in runs if run.part == part}
        if list(found["runs"]) != list(planned):
            problems.append(f"Mac {part} ran {list(found['runs'])}, planned were {list(planned)}")
        for name, result in found["runs"].items():
            problems += run_problems(name, planned.get(name, []), result)
            ran.update(result["names"])
            counted += result["counted"]
    if counted != len(names):
        problems.append(f"{counted} tests ran in all, {len(names)} are listed")
    problems += [f"Never ran: {name}" for name in names if ran[name] == 0]
    problems += [f"Ran {n} times: {name}" for name, n in ran.items() if n > 1]
    problems += [f"Not in the list: {name}" for name in ran if name not in set(names)]
    return problems


def folder():
    path = os.path.join(os.environ["RUNNER_TEMP"], "build-once")
    os.makedirs(path, exist_ok=True)
    return path


def load(name):
    try:
        with open(os.path.join(folder(), f"{name}.json")) as file:
            return json.load(file)
    except (OSError, ValueError):
        return None


def change(name, **values):
    saved = load(name) or {"seconds": {}, "runs": {}}
    for key, value in values.items():
        if isinstance(value, dict):
            saved.setdefault(key, {}).update(value)
        else:
            saved[key] = value
    with open(os.path.join(folder(), f"{name}.json"), "w") as file:
        json.dump(saved, file)


def output(*command):
    return subprocess.run(
        command, check=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True
    ).stdout.strip()


def versions():
    return {
        "tree": output("git", "rev-parse", "HEAD^{tree}"),
        "folder": os.getcwd(),
        "architecture": platform.machine(),
        "macOS": output("sw_vers", "-productVersion") + " " + output("sw_vers", "-buildVersion"),
        "Xcode": output("xcodebuild", "-version"),
        "Swift": output("swift", "--version"),
        "clang": output("clang", "--version").splitlines()[0],
        "zstd": output("zstd", "--version"),
        "Python": platform.python_version(),
        "image": os.environ.get("ImageVersion", "unknown"),
        "chip": output("sysctl", "-n", "machdep.cpu.brand_string"),
    }


def groups():
    found = {}
    for line in output("scripts/ci.sh", "groups").splitlines():
        key, value = shlex.split(line)[0].split("=", 1)
        found[key] = value
    return found


def stop_if(problems):
    for problem in problems[:100]:
        print(f"::error::{problem}", flush=True)
    if problems:
        sys.exit(f"RED: {len(problems)} problems.")


def list_tests():
    shown = subprocess.run(["swift", "test", "list", "--skip-build"], stdout=subprocess.PIPE, text=True)
    if shown.returncode != 0:
        sys.exit(f"Listing the tests ended with {shown.returncode}.")
    names = [line.strip() for line in shown.stdout.splitlines() if LISTED.fullmatch(line.strip())]
    change("build", names=names)
    runs = division(groups())
    for run in runs:
        print(f"Mac {run.part}, {run.name}: {len(chosen(run, names))} tests")
    print(f"All: {len(names)} tests")
    stop_if(division_problems(names, runs, EXPECTED))


def tests_in(paths):
    names, skipped, failed = [], [], 0
    for path in paths:
        for case in ElementTree.parse(path).iter("testcase"):
            name = f"{case.get('classname')}.{case.get('name')}"
            names.append(name)
            failed += case.find("failure") is not None
            if case.find("skipped") is not None:
                skipped.append(name)
    return names, skipped, failed


def match_names(names, wanted):
    known = {name.replace("/", "."): name for name in wanted}
    return [known.get(name.replace("/", "."), name) for name in names]


def run_tests(run, wanted):
    report = os.path.join(folder(), run.name)
    command = ["swift", "test", "--skip-build", "--xunit-output", f"{report}.xml"]
    command += [] if run.parallel else ["--no-parallel"]
    command += ["--filter", run.only] if run.only else []
    command += ["--skip", run.skip] if run.skip else []
    environment = dict(os.environ)
    if run.parallel:
        environment["SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH"] = "8"
    if run.group == "app":
        environment["RECALL_EXIT_TRACE"] = f"{report}.exit"
    print(f"::group::{run.name}, {len(wanted)} tests", flush=True)
    counted, ends, began = 0, [], time.time()
    process = subprocess.Popen(
        command, env=environment, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT
    )
    for raw in process.stdout:
        line = raw.decode("utf-8", "replace")
        sys.stdout.write(line)
        sys.stdout.flush()
        if found := TOTAL.match(line):
            counted += int(found[1])
            ends.append(found[2])
    code = process.wait()
    seconds = round(time.time() - began, 1)
    print("\n::endgroup::", flush=True)
    if os.path.exists(f"{report}.exit") and ends != ["passed"]:
        with open(f"{report}.exit", errors="replace") as file:
            print("What called exit:\n" + file.read()[:20000], flush=True)
    try:
        names, skipped, failed = tests_in(sorted(glob.glob(f"{report}*.xml")))
    except ElementTree.ParseError as error:
        print(f"::error::{run.name} left a damaged list of its tests: {error}", flush=True)
        names, skipped, failed = [], [], 0
    return {
        "code": code,
        "counted": counted,
        "ends": ends,
        "failed": failed,
        "names": match_names(names, wanted),
        "seconds": seconds,
        "skipped": match_names(skipped, wanted),
    }


def run_part(part):
    names, problems = load("build")["names"], []
    for run in division(groups()):
        if run.part != part:
            continue
        wanted = chosen(run, names)
        result = run_tests(run, wanted)
        change(part, runs={run.name: result}, seconds={f"tests {run.name}": result["seconds"]})
        print(f"SECONDS tests {run.name}: {result['seconds']}")
        print(f"{run.name}: {result['counted']} of {len(wanted)} tests, {len(result['skipped'])} skipped", flush=True)
        problems += run_problems(run.name, wanted, result)
    stop_if(problems)


def check_versions(part):
    here = versions()
    change(part, versions=here)
    for key, value in here.items():
        print(f"{key}: {value}")
    if part != "build":
        built = (load("build") or {}).get("versions", {})
        for key in here:
            if key not in SAME and built.get(key) != here[key]:
                print(f"::notice::{key} was {built.get(key)} in the build and is {here[key]} here.")
        stop_if(difference_problems(built, here))


def record_seconds(job, name, seconds):
    change(job, seconds={name: round(seconds, 1)})
    print(f"SECONDS {name}: {seconds:.1f}", flush=True)


def finish():
    built = load("build") or {}
    parts = {part: found for part in PARTS if (found := load(part)) and "versions" in found}
    runs = division(groups())
    results = {"build": os.environ["BUILD"], "tests": os.environ["TESTS"]}
    problems = final_problems(built, parts, runs, EXPECTED, results)
    lines, ran, skipped = [], collections.Counter(), collections.Counter()
    for name, seconds in built.get("seconds", {}).items():
        lines.append(f"build, {name}: {seconds} seconds")
    for part, found in parts.items():
        for name, seconds in found["seconds"].items():
            lines.append(f"Mac {part}, {name}: {seconds} seconds")
    for run in runs:
        result = parts.get(run.part, {}).get("runs", {}).get(run.name)
        if result:
            ran[run.group] += result["counted"]
            skipped[run.group] += len(result["skipped"])
    for group, wanted in EXPECTED.items():
        lines.append(f"{group}: {ran[group]} of {wanted} tests, {skipped[group]} of them skipped")
        if skipped[group] != SKIPPED_BEFORE[group]:
            print(f"::warning::{group}: {skipped[group]} tests skipped, {SKIPPED_BEFORE[group]} in the earlier run")
    lines.append(f"Total: {sum(ran.values())} of {sum(EXPECTED.values())} tests")
    lines.append("Result: " + (f"RED, {len(problems)} problems" if problems else "PASSED"))
    print("\n".join(lines), flush=True)
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as file:
        file.write("".join(f"- {line}\n" for line in lines + problems[:50]))
    stop_if(problems)


def main(arguments):
    command, *rest = arguments or [""]
    if command == "versions" and len(rest) == 1:
        check_versions(rest[0])
    elif command == "list" and not rest:
        list_tests()
    elif command == "tests" and len(rest) == 1 and rest[0] in PARTS:
        run_part(rest[0])
    elif command == "began" and len(rest) == 2:
        change(rest[0], began={rest[1]: time.time()})
    elif command == "ended" and len(rest) == 2:
        record_seconds(rest[0], rest[1], time.time() - load(rest[0])["began"][rest[1]])
    elif command == "finish" and not rest:
        finish()
    else:
        sys.exit("usage: scripts/build_once.py versions|tests|began|ended <job> [step], or list|finish")


if __name__ == "__main__":
    main(sys.argv[1:])
