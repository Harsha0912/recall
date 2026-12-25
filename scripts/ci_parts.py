import collections
import json
import os
import pathlib
import platform
import re
import shlex
import subprocess
import sys
import xml.etree.ElementTree as ElementTree

SAME = ["tree", "folder", "architecture", "Xcode", "Swift"]
LISTED = re.compile(r"\w+Tests\.\S.*")
PLACE = re.compile(r"(?<=\))/[^/:]+\.swift:\d+:\d+$")
TOTAL = re.compile(r"Test run with (\d+) tests? .*?\b(passed|failed) after ([\d.]+) seconds")
COLOR = re.compile(r"\x1b\[[0-9;]*m")
TREE = re.compile(r"[0-9a-f]{40}")

Run = collections.namedtuple("Run", "mac name group only never")


def output(*command):
    return subprocess.run(
        command, check=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True
    ).stdout


def division():
    return [Run(*line.split("\t")) for line in output("scripts/ci.sh", "division").splitlines()]


def usual():
    found = {}
    for line in output("scripts/ci.sh", "groups").splitlines():
        key, value = shlex.split(line)[0].split("=", 1)
        found[key] = value
    probes, legacy, app = found["probes"], found["legacy"], found["app"]
    return [
        Run("", "", "main", "", f"{probes}|{legacy}|{app}"),
        Run("", "", "serial", probes, ""),
        Run("", "", "legacy", legacy, ""),
        Run("", "", "app", app, f"{probes}|{legacy}"),
    ]


def macs(runs):
    return list(dict.fromkeys(run.mac for run in runs))


def chosen(run, names):
    return [
        name
        for name in names
        if (not run.only or re.search(run.only, name))
        and not (run.never and re.search(run.never, name))
    ]


def plain(listed):
    return [PLACE.sub("", name) for name in listed]


def place_problems(listed):
    problems, namesakes = [], collections.defaultdict(list)
    for name in listed:
        namesakes[PLACE.sub("", name).split(".", 1)[1]].append(name)
    for names in namesakes.values():
        placed = [name for name in names if PLACE.search(name)]
        targets = {name.split(".", 1)[0] for name in names}
        if placed and not 1 < len(targets) == len(names) == len(placed):
            problems += [f"Has a place without a reason: {name}" for name in placed]
    return problems


def line_homes(line, tests):
    suite = re.fullmatch(r"Suite (\w+) passed", line)
    test = re.fullmatch(r"Test (\w+\(.*?\)) .*passed", line)
    if suite:
        wanted = re.compile(rf"[./]{suite[1]}/")
    elif test:
        wanted = re.compile(rf"[./]{re.escape(test[1])}$")
    else:
        return []
    return [run for run, names in tests.items() if any(wanted.search(name) for name in names)]


def division_problems(listed, runs, groups, lines, modules):
    names = plain(listed)
    problems = place_problems(listed)
    problems += [f"Listed twice: {name}" for name, n in collections.Counter(names).items() if n > 1]
    if len({run.name for run in runs}) != len(runs):
        problems.append("Two parts have the same name")
    parts = {run.name: chosen(run, names) for run in runs}
    problems += [f"Empty part: {name}" for name, tests in parts.items() if not tests]
    times = collections.Counter(name for tests in parts.values() for name in set(tests))
    problems += [f"In no part: {name}" for name in sorted(set(names)) if times[name] == 0]
    problems += [f"In {n} parts: {name}" for name, n in sorted(times.items()) if n > 1]
    homes = collections.defaultdict(set)
    for run, tests in parts.items():
        for name in tests:
            if "/" in name:
                homes[re.sub(r"-\d+$", "", run), name.split("/", 1)[0]].add(run)
    problems += [f"Suite in several parts: {suite}" for (_, suite), runs_of in homes.items() if len(runs_of) > 1]
    for group in groups:
        divided = {name for run in runs if run.group == group.group for name in parts[run.name]}
        for name in sorted(divided ^ set(chosen(group, names))):
            problems.append(f"Not divided like the group {group.group}: {name}")
    strange = {run.group for run in runs} ^ {group.group for group in groups}
    problems += [f"Unknown or missing group: {name}" for name in sorted(strange)]
    found = {name.split(".", 1)[0] for name in names}
    problems += [f"No tests found in {name}" for name in sorted(modules - found)]
    for line in lines:
        if len(line_homes(line, parts)) != 1:
            problems.append(f"Not looked for exactly once: {line}")
    return problems


def major(version):
    found = re.match(r"\d+(?=\.)", version or "")
    return found and found[0]


def difference_problems(built, here):
    different = [key for key in SAME if not here.get(key) or built.get(key) != here.get(key)]
    if not major(here.get("macOS")) or major(built.get("macOS")) != major(here.get("macOS")):
        different.append("macOS")
    return [
        f"{key} differs: built with {built.get(key)!r}, here {here.get(key)!r}" for key in different
    ]


def run_problems(name, wanted, result):
    problems = []
    if result["ends"] != ["passed"]:
        problems.append(f"{name} has no single line saying its tests passed")
    if result["counted"] != len(wanted) or not wanted:
        problems.append(f"{name} ran {result['counted']} tests, {len(wanted)} were planned")
    planned, ran = collections.Counter(wanted), collections.Counter(result["names"])
    problems += [f"{name} didn't run {test}" for test in sorted((planned - ran).keys())]
    problems += [f"{name} ran {test} too often or by mistake" for test in sorted((ran - planned).keys())]
    if result["failed"]:
        problems.append(f"{name} has {result['failed']} failed tests")
    problems += [f"{name} doesn't say: {line}" for line in result["unsaid"]]
    return problems


def mac_problems(mac, listed, runs, found, built):
    names = plain(listed)
    planned = {run.name: chosen(run, names) for run in runs if run.mac == mac}
    problems = difference_problems(built, found["versions"])
    if list(found["runs"]) != list(planned):
        problems.append(f"Ran {list(found['runs'])}, planned were {list(planned)}")
    for name, result in found["runs"].items():
        problems += run_problems(name, planned.get(name, []), result)
    return [f"Mac {mac}: {problem}" for problem in problems]


def tests_problems(whole, found, runs, groups, lines, modules):
    if not whole or not whole.get("names"):
        return ["The list of all tests is missing"]
    problems = division_problems(whole["names"], runs, groups, lines, modules)
    ran = collections.Counter()
    for mac in macs(runs):
        if not found.get(mac):
            problems.append(f"Mac {mac} left no result")
            continue
        problems += mac_problems(mac, whole["names"], runs, found[mac], whole["versions"])
        for result in found[mac]["runs"].values():
            ran.update(result["names"])
    listed = collections.Counter(plain(whole["names"]))
    problems += [f"Never ran: {name}" for name in sorted((listed - ran).keys())]
    problems += [f"Ran too often or isn't listed: {name}" for name in sorted((ran - listed).keys())]
    return problems


def job_problems(env):
    problems = []
    push = env["EVENT"] == "push"
    wanted = {"QUICK": "success", "BUILD": "success", "PACKAGE": "success", "TESTS": "success"}
    if env["EVENT"] == "pull_request":
        wanted["PACKAGE"] = "skipped"
    if env["BUILD_REUSED"]:
        wanted["TESTS"] = "skipped"
    if (env["BUILD_REUSED"] or env["QUICK_REUSED"]) and not (push and env["REF"] == "refs/heads/main"):
        problems.append("Only main can rely on an earlier run")
    for job, result in wanted.items():
        if env[job] != result:
            problems.append(f"{job.lower()} ended with {env[job]!r}, {result!r} was expected")
    if not TREE.fullmatch(env["BUILD_TREE"]) or env["BUILD_TREE"] != env["QUICK_TREE"]:
        problems.append("The parts didn't test the same files")
    return problems


def folder():
    path = pathlib.Path(os.environ["RUNNER_TEMP"], "parts")
    path.mkdir(exist_ok=True)
    return path


def load(name):
    try:
        return json.loads((folder() / f"{name}.json").read_text())
    except (OSError, ValueError):
        return None


def save(name, value):
    (folder() / f"{name}.json").write_text(json.dumps(value))


def versions():
    return {
        "tree": output("git", "rev-parse", "HEAD^{tree}").strip(),
        "folder": os.getcwd(),
        "architecture": platform.machine(),
        "macOS": " ".join(output("sw_vers", f"-{key}Version").strip() for key in ("product", "build")),
        "Xcode": output("xcodebuild", "-version").strip(),
        "Swift": re.sub(r"^Target: .*$", "", output("swift", "--version"), flags=re.M).strip(),
    }


def modules():
    return {
        path.name
        for path in pathlib.Path("Tests").glob("*Tests")
        if any(re.search(r"@Test\b", file.read_text()) for file in path.rglob("*.swift"))
    }


def everything():
    return division(), usual(), output("scripts/ci.sh", "lines").splitlines(), modules()


def stop_if(problems):
    for problem in problems[:100]:
        print(f"::error::{problem}", flush=True)
    if problems:
        sys.exit(f"RED: {len(problems)} problems.")


def list_tests():
    shown = subprocess.run(["swift", "test", "list", "--skip-build"], stdout=subprocess.PIPE, text=True)
    if shown.returncode != 0:
        sys.exit(f"Listing the tests ended with {shown.returncode}.")
    listed = [line.strip() for line in shown.stdout.splitlines() if LISTED.fullmatch(line.strip())]
    save("all", {"names": listed, "versions": versions()})
    runs, *rest = everything()
    for run in runs:
        print(f"Mac {run.mac}, {run.name}: {len(chosen(run, plain(listed)))} tests")
    print(f"All: {len(listed)} tests")
    stop_if(division_problems(listed, runs, *rest))


def same():
    here = versions()
    for key, value in here.items():
        print(f"{key}: {value}")
    built = (load("all") or {}).get("versions", {})
    stop_if(difference_problems(built, here))
    if built["macOS"] != here["macOS"]:
        print(f"::notice::Built on macOS {built['macOS']}, tested here on {here['macOS']}")


def read_run(run, wanted, lines):
    base = pathlib.Path(os.environ["RUNNER_TEMP"])
    log = COLOR.sub("", (base / f"{run.name}.log").read_text(errors="replace"))
    known = {name.replace("/", "."): name for name in wanted}
    names, skipped, failed = [], [], 0
    for path in (base / f"{run.name}.xml", base / f"{run.name}-swift-testing.xml"):
        if not path.exists():
            continue
        for case in ElementTree.parse(path).iter("testcase"):
            name = f"{case.get('classname')}.{case.get('name')}"
            names.append(known.get(name, name))
            failed += case.find("failure") is not None
            if case.find("skipped") is not None:
                skipped.append(names[-1])
    ends = TOTAL.findall(log)
    return {
        "counted": sum(int(count) for count, _, _ in ends),
        "ends": [end for _, end, _ in ends],
        "failed": failed,
        "names": names,
        "seconds": round(sum(float(seconds) for _, _, seconds in ends)),
        "skipped": skipped,
        "unsaid": [line for line in lines if line not in log],
    }


def check(mac):
    whole = load("all")
    names = plain(whole["names"])
    runs = division()
    lines = output("scripts/ci.sh", "lines").splitlines()
    planned = {run.name: chosen(run, names) for run in runs if run.mac == mac}
    results = {}
    for run in runs:
        if run.mac == mac:
            own = [line for line in lines if run.name in line_homes(line, planned)]
            results[run.name] = read_run(run, planned[run.name], own)
            result = results[run.name]
            print(f"{run.name}: {result['counted']} tests in {result['seconds']} seconds, "
                  f"{len(result['skipped'])} skipped, {len(own)} looked for by name")
    found = {"runs": results, "versions": versions()}
    save(f"mac-{mac}", found)
    stop_if(mac_problems(mac, whole["names"], runs, found, whole["versions"]))


def finish():
    env = collections.defaultdict(str, os.environ)
    problems, summary = job_problems(env), []
    for job in ("QUICK", "BUILD", "TESTS", "PACKAGE"):
        print(f"{job.lower()}: {env[job]}")
    for title, run in (("quick", env["QUICK_REUSED"]), ("build and tests", env["BUILD_REUSED"])):
        if run:
            print(f"::notice title={title} skipped::These exact files already passed in {env['RUNS']}/{run}")
            summary.append(f"{title}: skipped, these exact files already passed in {env['RUNS']}/{run}")
        else:
            summary.append(f"{title}: ran here")
    if not env["BUILD_REUSED"]:
        whole, (runs, *rest) = load("all"), everything()
        found = {mac: load(f"mac-{mac}") for mac in macs(runs)}
        problems += tests_problems(whole, found, runs, *rest)
        if whole and whole["versions"]["tree"] != env["BUILD_TREE"]:
            problems.append("The listed tests come from other files")
        for run in runs:
            result = ((found[run.mac] or {}).get("runs") or {}).get(run.name)
            if result:
                summary.append(
                    f"Mac {run.mac}, {run.name}: {result['counted']} tests in {result['seconds']} seconds, "
                    f"{len(result['skipped'])} skipped"
                )
        summary.append(f"{len((whole or {}).get('names', []))} tests listed")
    summary.append(f"Red, {len(problems)} problems" if problems else "Passed")
    print("\n".join(summary), flush=True)
    with open(env["GITHUB_STEP_SUMMARY"], "a") as file:
        file.write("".join(f"- {line}\n" for line in summary + problems[:50]))
    stop_if(problems)
    pathlib.Path("tested.txt").write_text(env["BUILD_TREE"] + "\n")


if __name__ == "__main__":
    words = sys.argv[1:]
    if words == ["list"]:
        list_tests()
    elif words == ["same"]:
        same()
    elif words == ["finish"]:
        finish()
    elif len(words) == 2 and words[0] == "check" and words[1] in macs(division()):
        check(words[1])
    else:
        sys.exit("usage: scripts/ci_parts.py list|same|check <mac>|finish")
