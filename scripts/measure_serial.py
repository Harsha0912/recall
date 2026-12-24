import collections
import json
import os
import platform
import re
import resource
import signal
import statistics
import subprocess
import sys
import threading
import time

ORDERS = {
    "1": ["today", "3", "4", "6"],
    "2": ["4", "6", "today", "3"],
    "3": ["6", "today", "3", "4"],
}
WAYS = ORDERS["1"]
EXPECTED = 897
LONGEST = 1200
TODAY = "4acef9eb2"
SAME = ["tree", "folder", "macOS", "Xcode", "Swift"]
ENDED = re.compile(
    r"\S Test (?!run |case )(.+?)(?: with \d+ test cases?)? (passed after|failed after|skipped)"
)
TOTAL = re.compile(r"\S Test run with (\d+) tests? .*?\b(passed|failed) after ([\d.]+) seconds")
PART = re.compile(r"^===== (sound-\d): ended with (.+) after (\d+) seconds$", re.M)


def folder():
    path = os.path.join(os.environ["RUNNER_TEMP"], "measured")
    os.makedirs(path, exist_ok=True)
    return path


def load(name):
    try:
        with open(os.path.join(folder(), f"{name}.json")) as file:
            return json.load(file)
    except (OSError, ValueError):
        return {}


def save(name, values):
    with open(os.path.join(folder(), f"{name}.json"), "w") as file:
        json.dump(values, file)


def output(*command):
    return subprocess.run(command, check=True, stdout=subprocess.PIPE, text=True).stdout.strip()


def versions():
    return {
        "tree": output("git", "rev-parse", "HEAD^{tree}"),
        "folder": os.getcwd(),
        "macOS": output("sw_vers", "-productVersion") + " " + output("sw_vers", "-buildVersion"),
        "Xcode": output("xcodebuild", "-version"),
        "Swift": output("swift", "--version"),
        "image": os.environ.get("ImageVersion", "unknown"),
        "chip": output("sysctl", "-n", "machdep.cpu.brand_string"),
        "cores": output("sysctl", "-n", "hw.ncpu"),
        "memory": output("sysctl", "-n", "hw.memsize"),
        "architecture": platform.machine(),
    }


def check_versions(job):
    here = versions()
    print("\n".join(f"{key}: {value}" for key, value in here.items()), flush=True)
    if job == "build":
        return save("build", {"versions": here})
    built = load("build").get("versions", {})
    changed = [key for key in SAME if built.get(key) != here[key]]
    if changed:
        sys.exit("This Mac differs from the one that built: " + ", ".join(changed))


def under(pid):
    found = subprocess.run(["pgrep", "-P", str(pid)], stdout=subprocess.PIPE, text=True).stdout
    return [each for child in found.split() for each in [int(child), *under(child)]]


def watch(process, most):
    while process.poll() is None:
        pids = ",".join(map(str, under(process.pid))) or "0"
        shown = subprocess.run(
            ["ps", "-o", "rss=", "-p", pids], stdout=subprocess.PIPE, text=True
        ).stdout
        most["memory"] = max(most["memory"], sum(map(int, shown.split())) // 1024)
        most["load"] = max(most["load"], os.getloadavg()[0])
        time.sleep(5)


def read_result(text):
    names, red = collections.Counter(), set()
    for name, ending in ENDED.findall(text):
        names[name] += 1
        if ending == "failed after":
            red.add(name)
    totals = TOTAL.findall(text)
    return {
        "names": names,
        "red": sorted(red),
        "counted": sum(int(count) for count, _, _ in totals),
        "tests": [float(seconds) for _, _, seconds in totals],
    }


def run(way, mac):
    temporary = os.path.join(folder(), f"{mac}-{way}")
    os.makedirs(temporary)
    environment = {**os.environ, "RUNNER_TEMP": temporary}
    script = "scripts/serial_today.sh" if way == "today" else "scripts/ci.sh"
    if way != "today":
        environment["SOUND_PROCESSES"] = way
    path = os.path.join(temporary, "shown.log")
    before, began = resource.getrusage(resource.RUSAGE_CHILDREN), time.monotonic()
    most = {"memory": 0, "load": 0.0}
    with open(path, "wb") as log:
        process = subprocess.Popen(
            [script, "serial"], env=environment, stdin=subprocess.DEVNULL,
            stdout=log, stderr=subprocess.STDOUT,
        )
        watcher = threading.Thread(target=watch, args=(process, most), daemon=True)
        watcher.start()
        try:
            code = process.wait(LONGEST)
        except subprocess.TimeoutExpired:
            code = f"stopped after {LONGEST} seconds"
            for pid in [*under(process.pid), process.pid]:
                try:
                    os.kill(pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
            process.wait()
    seconds = time.monotonic() - began
    after = resource.getrusage(resource.RUSAGE_CHILDREN)
    watcher.join()
    with open(path, encoding="utf-8", errors="replace") as file:
        shown = file.read()
    print(f"::group::{way}, everything it printed", flush=True)
    sys.stdout.buffer.write(shown.encode("utf-8", "replace"))
    print("\n::endgroup::", flush=True)
    tested = os.path.join(temporary, "process-and-audio-tests.log")
    if os.path.exists(tested):
        with open(tested, encoding="utf-8", errors="replace") as file:
            result = read_result(file.read())
    else:
        result = read_result(shown)
    parts = [[name, code, int(took)] for name, code, took in PART.findall(shown)]
    return {
        **result,
        **most,
        "code": code,
        "seconds": round(seconds),
        "computing": round(
            after.ru_utime + after.ru_stime - before.ru_utime - before.ru_stime
        ),
        "parts": parts,
    }


def problems_of(way, result, first):
    problems = []
    if result["code"] != 0:
        problems.append(f"{way} ended with {result['code']}")
    if result["counted"] != EXPECTED:
        problems.append(f"{way} counted {result['counted']} tests, {EXPECTED} expected")
    here, there = collections.Counter(result["names"]), collections.Counter(first)
    if sum(here.values()) != EXPECTED:
        problems.append(f"{way} named {sum(here.values())} tests, {EXPECTED} expected")
    problems += [f"{way} didn't run {name}" for name in sorted(there - here)]
    problems += [f"{way} ran {name} more often" for name in sorted(here - there)]
    return problems + [f"{way} RED TEST: {name}" for name in result["red"]]


def line_of(mac, way, result):
    parts = ", ".join(f"{name} {seconds}" for name, _, seconds in result["parts"])
    return (
        f"Mac {mac}, {way}: {result['seconds']} seconds, {result['computing']} of them computing"
        f" on all cores together, {result['counted']} tests, code {result['code']},"
        f" red {', '.join(result['red']) or 'none'}, most memory {result['memory']} MB,"
        f" highest load {result['load']:.1f}" + (f" ({parts})" if parts else "")
    )


def measure(mac):
    if not output("git", "hash-object", "scripts/serial_today.sh").startswith(TODAY):
        sys.exit("scripts/serial_today.sh isn't today's script.")
    results, problems = {}, []
    for way in ORDERS[mac]:
        results[way] = run(way, mac)
        print("MEASURED " + line_of(mac, way, results[way]), flush=True)
        save(f"mac-{mac}", results)
    names = results["today"]["names"]
    for way, result in results.items():
        problems += problems_of(way, result, names)
    for problem in problems[:200]:
        print(f"::error::{problem}", flush=True)
    print("\n".join("MEASURED " + line_of(mac, way, r) for way, r in results.items()), flush=True)
    if problems:
        sys.exit(1)


def finish():
    macs = {mac: load(f"mac-{mac}") for mac in ORDERS}
    lines, problems, first = [], [], None
    for way in WAYS:
        found = {mac: results[way] for mac, results in macs.items() if way in results}
        problems += [f"Mac {mac} has no result for {way}" for mac in macs if mac not in found]
        if way == "today" and found:
            first = next(iter(found.values()))["names"]
        for mac, result in found.items():
            lines.append(line_of(mac, way, result))
            problems += [f"Mac {mac}: {p}" for p in problems_of(way, result, first or {})]
        if found:
            seconds = sorted(result["seconds"] for result in found.values())
            computing = statistics.median(result["computing"] for result in found.values())
            lines.append(f"{way}: middle {statistics.median(seconds)} of {seconds}, computing {computing}")
    print("\n".join(lines + problems[:200]), flush=True)
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as file:
        file.write("".join(f"- {line}\n" for line in lines + problems[:200]))
    if problems:
        sys.exit(f"RED: {len(problems)} problems")


def step(name, command):
    began = time.monotonic()
    code = subprocess.run(command).returncode
    print(f"SECONDS {name}: {time.monotonic() - began:.1f}", flush=True)
    sys.exit(code)


def main(arguments):
    command, *rest = arguments or [""]
    if command == "versions" and len(rest) == 1:
        check_versions(rest[0])
    elif command == "measure" and len(rest) == 1 and rest[0] in ORDERS:
        measure(rest[0])
    elif command == "time" and len(rest) > 1:
        step(rest[0], rest[1:])
    elif command == "finish" and not rest:
        finish()
    else:
        sys.exit("usage: measure_serial.py versions <job>, measure <Mac>, time <name> <command> or finish")


if __name__ == "__main__":
    main(sys.argv[1:])
