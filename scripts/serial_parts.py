import collections
import glob
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import time
import xml.etree.ElementTree as ElementTree

USUAL_SECONDS = {
    "CallStopTests/": 16,
    "ClipStartTests/": 9,
    "LateStartTests/": 6,
    "LostSoundTests/": 4,
    "MeetingAudioInputTests/": 8,
    "MeetingEndTests/": 34,
    "MicRestartWaitTests/": 3,
    "MicrophoneEndTests/": 3,
    "MicrophoneGapTests/": 16,
    "PauseDeletesTheLastMinuteTests/": 32,
    "PauseDropsWaitingWordsTests/": 4,
    "PauseDuringSaveTests/": 25,
    "StuckCheckTests/": 23,
    "SystemAudioBlockedRestartTests/": 14,
    "SystemAudioRecoveryTests/": 17,
    "aClipSavedAfterTheScreenLocksDoesNotStartRetries": 4,
    "aLineTooSlowForOneTryCarriesOnUntilTheSpeechCheckModelIsThere": 6,
    "aModelThatCannotRunEndsTheTimerForBothStreams": 12,
    "aQuickResumeStartsRetriesAgain": 13,
    "anAppThatReallyPlaysSilenceIsTriedLessAndLessOften": 7,
    "anInterruptionWhileOpeningKeepsTheSecondCaptureOut": 4,
    "lockingEndsRetriesBeforeTheMicrophoneHasStopped": 5,
    "retriesEndWithRecordingAndReturnWithIt": 24,
}
OTHER_SECONDS_PER_TEST = 0.22
MOST_PROCESSES = 8
LISTED = re.compile(r"\w+Tests\.\S.*")
SOURCE = re.compile(r"\)/[^/]+\.swift:\d+(:\d+)?$")
TOTAL = re.compile(r"^\S+ Test run with (\d+) tests? .*?\b(passed|failed) after ")


def plain(name):
    return SOURCE.sub(")", name).replace("`", "").replace("/", ".")


def whole(name):
    path = name.split("(", 1)[0].split(".", 1)[1].replace("`", "")
    return path.split("/")[0] + "/" if "/" in path else path


def divide(names, processes):
    sizes = collections.Counter(whole(name) for name in names)
    seconds = {
        key: USUAL_SECONDS.get(key, size * OTHER_SECONDS_PER_TEST) for key, size in sizes.items()
    }
    parts = [[0.0, []] for _ in range(processes)]
    for key in sorted(sizes, key=lambda key: (-seconds[key], key)):
        part = min(parts, key=lambda part: part[0])
        part[0] += seconds[key]
        part[1].append(key)
    return [sorted(keys) for _, keys in parts]


def pattern(module, keys):
    suites = [re.escape(key[:-1]) for key in keys if key.endswith("/")]
    tests = [re.escape(key) for key in keys if not key.endswith("/")]
    choices = []
    if suites:
        choices.append(f"{module}({'|'.join(suites)})/")
    if tests:
        choices.append(f"{module}`?({'|'.join(tests)})`?\\(")
    return "|".join(choices)


def plan_of(names, probes, module, processes):
    wanted = [name for name in names if re.search(probes, name)]
    sounds = [name for name in wanted if re.search(module, name)]
    runs = {}
    for number, keys in enumerate(divide(sounds, processes), 1):
        only = pattern(module, keys)
        tests = [name for name in names if only and re.search(only, name)]
        runs[f"sound-{number}"] = {"only": only, "tests": tests}
    others = [name for name in wanted if not re.search(module, name)]
    runs["others"] = {"only": probes, "tests": others}
    return {"wanted": wanted, "runs": runs}


def plan_problems(plan):
    listed = collections.Counter(plan["wanted"])
    planned = collections.Counter(name for run in plan["runs"].values() for name in run["tests"])
    problems = [] if listed else ["No tests are listed"]
    problems += [f"Listed twice: {name}" for name, times in listed.items() if times > 1]
    problems += [f"Empty part: {name}" for name, run in plan["runs"].items() if not run["tests"]]
    problems += [f"In no part: {name}" for name in listed if planned[name] == 0]
    problems += [f"In {times} parts: {name}" for name, times in planned.items() if times > 1]
    problems += [f"Not meant to run here: {name}" for name in planned if name not in listed]
    homes = collections.defaultdict(set)
    for part, run in plan["runs"].items():
        if part != "others":
            for name in run["tests"]:
                homes[whole(name)].add(part)
    problems += [f"Divided: {key}" for key, parts in homes.items() if len(parts) > 1]
    return problems


def result_of(folder, name):
    counted, ends, names, skipped, failed = 0, [], [], 0, 0
    try:
        with open(os.path.join(folder, f"{name}.log"), encoding="utf-8", errors="replace") as file:
            for line in file:
                if found := TOTAL.match(line):
                    counted += int(found[1])
                    ends.append(found[2])
        for path in sorted(glob.glob(os.path.join(folder, f"{name}*.xml"))):
            for case in ElementTree.parse(path).iter("testcase"):
                names.append(plain(f"{case.get('classname')}.{case.get('name')}"))
                skipped += case.find("skipped") is not None
                failed += case.find("failure") is not None
    except (OSError, ElementTree.ParseError) as error:
        return {"unreadable": str(error)}
    return {"counted": counted, "ends": ends, "names": names, "skipped": skipped, "failed": failed}


def run_problems(name, tests, result):
    if "unreadable" in result:
        return [f"{name} left no readable result: {result['unreadable']}"]
    problems = []
    if not result["ends"] or set(result["ends"]) != {"passed"}:
        problems.append(f"{name} never said that its tests passed")
    if not tests or result["counted"] != len(tests):
        problems.append(f"{name} ran {result['counted']} tests, {len(tests)} were planned")
    if result["failed"]:
        problems.append(f"{name} has {result['failed']} failed tests")
    planned = collections.Counter(plain(test) for test in tests)
    ran = collections.Counter(result["names"])
    problems += [f"{name} didn't run {test}" for test in sorted(planned - ran)]
    problems += [f"{name} ran {test} too often or by mistake" for test in sorted(ran - planned)]
    return problems


def say(text):
    sys.stdout.buffer.write(text.encode("utf-8", "replace") + b"\n")
    sys.stdout.buffer.flush()


def stop_if(problems):
    mark = "::error::" if os.environ.get("GITHUB_ACTIONS") == "true" else "RED: "
    for problem in problems[:100]:
        say(mark + problem)
    if problems:
        sys.exit(f"{len(problems)} problems with the one-at-a-time tests.")


def load(folder):
    with open(os.path.join(folder, "plan.json"), encoding="utf-8") as file:
        return json.load(file)


def make_plan(probes, module, folder, processes):
    if not processes.isdigit() or not 1 <= int(processes) <= MOST_PROCESSES:
        sys.exit(f"SOUND_PROCESSES must be 1 to {MOST_PROCESSES}, not {processes!r}.")
    shown = subprocess.run(["swift", "test", "list", "--skip-build"], stdout=subprocess.PIPE)
    if shown.returncode != 0:
        sys.exit(f"Listing the tests ended with {shown.returncode}.")
    lines = [line.strip() for line in shown.stdout.decode("utf-8", "replace").splitlines()]
    plan = plan_of([line for line in lines if LISTED.fullmatch(line)], probes, module, int(processes))
    for name, run in plan["runs"].items():
        say(f"{name}: {len(run['tests'])} tests")
    say(f"One at a time: {len(plan['wanted'])} tests listed")
    stop_if(plan_problems(plan))
    shutil.rmtree(folder, ignore_errors=True)
    os.makedirs(folder)
    with open(os.path.join(folder, "plan.json"), "w", encoding="utf-8") as file:
        json.dump(plan, file)


def under(pid):
    found = subprocess.run(["pgrep", "-P", str(pid)], stdout=subprocess.PIPE, text=True).stdout
    return [each for child in found.split() for each in [int(child), *under(child)]]


def end(process):
    for pid in [*under(process.pid), process.pid]:
        try:
            os.kill(pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    process.wait()


def show(folder, name, summary):
    say(f"===== {name}: {summary}")
    with open(os.path.join(folder, f"{name}.log"), "rb") as file:
        shutil.copyfileobj(file, sys.stdout.buffer)
    say(f"===== end of {name}")


def run_sounds(folder, limit):
    runs = {name: run for name, run in load(folder)["runs"].items() if name != "others"}
    running, codes, began = {}, {}, time.monotonic()
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    try:
        for name, run in runs.items():
            command = ["swift", "test", "--skip-build", "--ignore-lock", "--no-parallel"]
            command += ["--xunit-output", os.path.join(folder, f"{name}.xml")]
            command += ["--filter", run["only"]]
            with open(os.path.join(folder, f"{name}.log"), "wb") as log:
                running[name] = subprocess.Popen(
                    command, stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT
                )
        while running:
            time.sleep(0.2)
            seconds = time.monotonic() - began
            for name, process in list(running.items()):
                if process.poll() is None and seconds < limit:
                    continue
                late = process.returncode is None
                if late:
                    end(process)
                del running[name]
                codes[name] = f"stopped after {limit} seconds" if late else process.returncode
                show(folder, name, f"ended with {codes[name]} after {seconds:.0f} seconds")
    finally:
        for process in running.values():
            end(process)
    stop_if([f"{name} ended with {code}" for name, code in codes.items() if code != 0])


def check(folder):
    plan = load(folder)
    problems, counted, skipped = plan_problems(plan), 0, 0
    for name, run in plan["runs"].items():
        result = result_of(folder, name)
        problems += run_problems(name, run["tests"], result)
        counted += result.get("counted", 0)
        skipped += result.get("skipped", 0)
    say(f"One at a time: {counted} of {len(plan['wanted'])} tests ran, {skipped} of them skipped")
    if counted != len(plan["wanted"]):
        problems.append(f"{counted} tests ran in all, {len(plan['wanted'])} are listed")
    stop_if(problems)


def main(arguments):
    command, *rest = arguments or [""]
    if command == "plan" and len(rest) == 4:
        make_plan(*rest)
    elif command == "run" and len(rest) == 2 and rest[1].isdigit():
        run_sounds(rest[0], int(rest[1]))
    elif command == "check" and len(rest) == 1:
        check(rest[0])
    else:
        sys.exit("usage: serial_parts.py plan <probes> <module> <folder> <processes>, run <folder> <seconds> or check <folder>")


if __name__ == "__main__":
    main(sys.argv[1:])
