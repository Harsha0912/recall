import concurrent.futures
import os
import pathlib
import re
import subprocess
import sys
import tempfile
import time
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))

import serial_parts as parts

MODULE = r"^RecallAudioTests\."
SHOWN = subprocess.run(
    ["bash", str(ROOT / "scripts/ci.sh"), "groups"], stdout=subprocess.PIPE, text=True, check=True
).stdout
PROBES = re.search(r"^probes='(.*)'$", SHOWN, re.M)[1]
WORDS = [word for word in PROBES.split("|") if word.isidentifier() and word != "updateProcessHealth"]
SUITES = re.findall(r"RecallServerTests\\\.(\w+)/", PROBES)
WITH_CASES = {
    "audioHeardWhileLockedDuringAStartIsNotKeptAfterTheUnlock": "(pausedDuringTheStart:)",
    "turningOffWaitsForADeletionThatIsStillRunning": "(undone:)",
}
SOUNDS = [
    *[f"RecallAudioTests.{suite}Tests/{test}()" for suite in "ABCDEFGHIJ" for test in "abcdefg"],
    *[f"RecallAudioTests.{letter}Sound()" for letter in "abcdefghijklmnopqrstuvwxyz"],
    "RecallAudioTests.aSoundInTwoFiles()/FirstTests.swift:9",
    "RecallAudioTests.aSoundInTwoFiles()/SecondTests.swift:12",
    "RecallAudioTests.audioHeardWhileLockedDuringAStartIsNotKeptAfterTheUnlock(pausedDuringTheStart:)",
]
OTHERS = [
    "RecallKitTests.UpdateProcessHealthTests/updateProcessHealthPreservesHistoryAcrossRollback()",
    "RecallKitTests.UpdateProcessHealthTests/updateProcessHealthRejectsCallBeforeStop()",
    *[f"RecallServerTests.{word}{WITH_CASES.get(word, '()')}" for word in WORDS],
    *[f"RecallServerTests.{suite}/aPictureIsShared()" for suite in SUITES],
]
ELSEWHERE = ["RecallCoreTests.aWordIsKept()", "RecallAppTests.PanelTests/aPanelOpens()"]
NAMES = SOUNDS + OTHERS + ELSEWHERE
FAKE_SWIFT = r"""#!/usr/bin/python3 -I
import os, re, sys, time
from xml.sax.saxutils import quoteattr
words = sys.argv[1:]
value = lambda key: words[words.index(key) + 1] if key in words else None
names = open(os.environ["FAKE_NAMES"]).read().splitlines()
if words[:2] == ["test", "list"]:
    print("Building for debugging...", *names, sep="\n")
    sys.exit()
only, skip, report = value("--filter"), value("--skip"), value("--xunit-output")
mistake = os.environ.get("FAKE_MISTAKE", "")
target = os.environ.get("FAKE_TARGET", "sound-2")
here = os.path.basename(report) == target + ".xml"
if here and mistake == "hang":
    time.sleep(600)
if here and mistake == "crash":
    sys.exit(1)
ran = [n for n in names if re.search(only, n) and not (skip and re.search(skip, n))]
if here and mistake == "nothing":
    ran = []
if here and mistake == "lost":
    ran = ran[1:]
if here and mistake == "swapped":
    ran = ran[1:] + ran[-1:]
suites = set()
with open(report.replace(".xml", "-swift-testing.xml"), "w") as file:
    file.write("<testsuites><testsuite>")
    for name in ran:
        name = re.sub(r"\)/[^/]+$", ")", name)
        suite, test = name.replace("/", ".").rsplit(".", 1)
        suites.add(suite.split(".")[-1])
        file.write(f"<testcase classname={quoteattr(suite)} name={quoteattr(test)} />")
        cases = "" if test.endswith("()") else " with 2 test cases"
        print(f"\u2714 Test {test}{cases} passed after 0.001 seconds.")
    file.write("</testsuite></testsuites>")
for suite in suites:
    print(f"\u2714 Suite {suite} passed after 0.001 seconds.")
print(f"\u2714 Test run with {len(ran)} tests in 3 suites passed after 0.1 seconds.")
if here and mistake == "no-report":
    os.remove(report.replace(".xml", "-swift-testing.xml"))
if here and mistake == "red":
    sys.exit(1)
"""


class Division(unittest.TestCase):
    def plan(self, processes=4, names=NAMES):
        return parts.plan_of(names, PROBES, MODULE, processes)

    def test_every_number_of_processes_runs_every_test_once(self):
        for processes in range(1, parts.MOST_PROCESSES + 1):
            plan = self.plan(processes)
            self.assertEqual(parts.plan_problems(plan), [])
            ran = [name for run in plan["runs"].values() for name in run["tests"]]
            self.assertEqual(sorted(ran), sorted(SOUNDS + OTHERS))
            self.assertEqual(plan["runs"]["others"]["tests"], OTHERS)
            self.assertEqual(len(plan["runs"]), processes + 1)

    def test_the_usual_seconds_are_spread_evenly(self):
        names = [
            f"RecallAudioTests.{key}aTest()" if key.endswith("/") else f"RecallAudioTests.{key}()"
            for key in parts.USUAL_SECONDS
        ]
        loads = [sum(parts.USUAL_SECONDS[key] for key in keys) for keys in parts.divide(names, 4)]
        self.assertLess(max(loads) - min(loads), 8)

    def test_a_name_that_begins_like_another_stays_apart(self):
        names = [f"RecallAudioTests.{name}" for name in ("aCall()", "aCallEnds()", "Call/a()", "CallEnd/a()")]
        for key in ("aCall", "aCallEnds", "Call/", "CallEnd/"):
            only = parts.pattern(MODULE, [key])
            self.assertEqual(len([name for name in names if re.search(only, name)]), 1)

    def test_mistakes_in_a_plan_are_found(self):
        name = SOUNDS[0]
        home = next(k for k, run in self.plan()["runs"].items() if name in run["tests"])
        other = "sound-1" if home != "sound-1" else "sound-2"
        lost, double, divided, empty = (self.plan() for _ in range(4))
        lost["runs"][home]["tests"].remove(name)
        self.assertIn(f"In no part: {name}", parts.plan_problems(lost))
        double["runs"][other]["tests"].append(name)
        self.assertIn(f"In 2 parts: {name}", parts.plan_problems(double))
        divided["runs"][home]["tests"].remove(name)
        divided["runs"][other]["tests"].append(name)
        self.assertIn("Divided: ATests/", parts.plan_problems(divided))
        empty["runs"]["others"]["tests"] = []
        self.assertIn("Empty part: others", parts.plan_problems(empty))
        self.assertIn(f"Listed twice: {name}", parts.plan_problems(self.plan(names=[*NAMES, name])))
        self.assertTrue(parts.plan_problems(self.plan(names=[])))


class WholeGroup(unittest.TestCase):
    def serial(self, mistake="", target="sound-2", names=NAMES, processes="4"):
        with tempfile.TemporaryDirectory() as folder:
            folder = pathlib.Path(folder)
            (folder / "bin").mkdir()
            (folder / "bin/swift").write_text(FAKE_SWIFT)
            (folder / "bin/swift").chmod(0o755)
            (folder / "names").write_text("\n".join(names))
            environment = {
                **os.environ,
                "PATH": f"{folder / 'bin'}:{os.environ['PATH']}",
                "RUNNER_TEMP": str(folder),
                "FAKE_NAMES": str(folder / "names"),
                "FAKE_MISTAKE": mistake,
                "FAKE_TARGET": target,
                "SOUND_PROCESSES": processes,
            }
            environment.pop("GITHUB_ACTIONS", None)
            done = subprocess.run(
                ["bash", str(ROOT / "scripts/ci.sh"), "serial"],
                env=environment, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=120,
            )
            return done.returncode, done.stdout.decode("utf-8", "replace")

    def together(self, runs):
        with concurrent.futures.ThreadPoolExecutor(4) as pool:
            return list(pool.map(lambda run: self.serial(**run), runs))

    def test_a_good_run_passes(self):
        for code, shown in self.together([{"processes": number} for number in ("1", "4", "6")]):
            self.assertEqual(code, 0, shown[-3000:])
            total = len(SOUNDS + OTHERS)
            self.assertIn(f"One at a time: {total} of {total} tests ran, 0 of them skipped", shown)

    def test_a_process_that_goes_wrong_is_red_and_the_others_still_run(self):
        mistakes = {
            "crash": "never said that its tests passed",
            "red": "",
            "nothing": "ran 0 tests",
            "lost": "didn't run",
            "swapped": "too often or by mistake",
            "no-report": "didn't run",
        }
        runs = [{"target": t, "mistake": m} for t in ("sound-2", "others") for m in mistakes]
        for run, (code, shown) in zip(runs, self.together(runs)):
            with self.subTest(**run):
                self.assertNotEqual(code, 0)
                self.assertIn(mistakes[run["mistake"]], shown)
                self.assertIn("===== end of sound-4", shown)
                self.assertIn("One at a time: ", shown.split("===== end of sound-4")[1])

    def test_a_missing_named_test_is_red(self):
        gone = (SOUNDS[-1], OTHERS[0], OTHERS[5], OTHERS[-1])
        runs = [{"names": [name for name in NAMES if name != one]} for one in gone]
        for name, (code, _) in zip(gone, self.together(runs)):
            with self.subTest(name=name):
                self.assertNotEqual(code, 0)

    def test_a_wrong_number_of_processes_is_refused(self):
        for code, _ in self.together([{"processes": number} for number in ("0", "9", "four")]):
            self.assertNotEqual(code, 0)

    def test_a_process_that_hangs_is_stopped_and_red(self):
        with tempfile.TemporaryDirectory() as folder:
            folder = pathlib.Path(folder)
            (folder / "swift").write_text(FAKE_SWIFT)
            (folder / "swift").chmod(0o755)
            (folder / "names").write_text("\n".join(NAMES))
            environment = {
                **os.environ, "PATH": f"{folder}:{os.environ['PATH']}",
                "FAKE_NAMES": str(folder / "names"), "FAKE_MISTAKE": "hang",
            }
            script = [sys.executable, "-IB", str(ROOT / "scripts/serial_parts.py")]
            out = str(folder / "out")
            subprocess.run([*script, "plan", PROBES, MODULE, out, "3"], env=environment, check=True, stdout=subprocess.PIPE)
            began = time.monotonic()
            done = subprocess.run([*script, "run", out, "5"], env=environment, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
            self.assertNotEqual(done.returncode, 0)
            self.assertIn(b"sound-2 ended with stopped after 5 seconds", done.stdout)
            self.assertIn(b"===== end of sound-3", done.stdout)
            self.assertLess(time.monotonic() - began, 50)


if __name__ == "__main__":
    unittest.main()
