import concurrent.futures
import copy
import json
import os
import pathlib
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
os.chdir(ROOT)

import ci_parts as parts
import ci_tested

RUNS, GROUPS, LINES, MODULES = parts.everything()
MACS = parts.macs(RUNS)
LETTERS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
PLACED = [
    "RecallKeychainTests.theKeyKeepsItsAccount()/KeychainKeyStoreTests.swift:68:2",
    "RecallStorageTests.theKeyKeepsItsAccount()/KeyNameTests.swift:17:2",
]


def named_test(line):
    if suite := re.fullmatch(r"Suite (\w+) passed", line):
        module = "RecallScreenTests" if suite[1].startswith("Legacy") else "RecallServerTests"
        return f"{module}.{suite[1]}/aTest()"
    test = re.match(r"Test (\w+\(.*?\))", line)[1]
    if test.startswith("timelineZoom"):
        return f"RecallAppTests.{test}"
    if test.startswith("updateProcessHealth"):
        return f"RecallKitTests.UpdateProcessHealthTests/{test}"
    if test.startswith("audio"):
        return f"RecallAudioTests.{test}"
    module = "RecallScreenTests" if line in LINES[-6:] else "RecallKitTests"
    suite = "" if "exactFrame" in test or module == "RecallKitTests" else "LegacyFrameTests/"
    return f"{module}.{suite}{test}"


SAID = {}
for said in LINES:
    SAID.setdefault(named_test(said), []).append(said)
LISTED = [
    *SAID,
    *[f"{module}.aTest(kind:)" for module in sorted(MODULES)],
    *[
        f"{module}.{letter}Tests/{test}()"
        for module in sorted(MODULES) for letter in LETTERS for test in ("bTest", "cTest")
    ],
    *PLACED,
]
NAMES = parts.plain(LISTED)
EXACT = ["tree", "folder", "architecture", "Xcode", "Swift"]
VERSIONS = {**{key: "same" for key in EXACT}, "tree": "a" * 40, "macOS": "26.7.3 25G342"}
WHOLE = {"names": LISTED, "versions": VERSIONS}
JOBS = {
    "EVENT": "pull_request", "REF": "refs/pull/1/merge", "QUICK": "success", "BUILD": "success",
    "TESTS": "success", "PACKAGE": "skipped", "QUICK_TREE": "a" * 40, "BUILD_TREE": "a" * 40,
    "QUICK_REUSED": "", "BUILD_REUSED": "", "RUNS": "runs",
}
MAIN = {**JOBS, "EVENT": "push", "REF": "refs/heads/main", "PACKAGE": "success"}
SKIPPED = {**MAIN, "QUICK_REUSED": "7", "BUILD_REUSED": "7", "TESTS": "skipped"}
FAKE_SWIFT = """
import atexit, fcntl, json, os, re, subprocess, sys, time
from xml.sax.saxutils import quoteattr
words = sys.argv[1:]
value = lambda key: words[words.index(key) + 1] if key in words else None
plan = json.load(open(os.environ["FAKE_PLAN"]))
report = value("--xunit-output")
part = os.path.basename(report or "")[:-len(".xml")]
fake = lambda key: os.environ.get(key) if os.environ.get("FAKE_PART", part) == part else None
if words[:2] == ["test", "list"]:
    print("\\n".join(["Building for debugging...", *plan["listed"]]))
    sys.exit()
if "FAKE_RECORD" in os.environ:
    with open(os.environ["FAKE_RECORD"], "a") as file:
        file.write(json.dumps({"part": part, "words": words, "env": dict(os.environ)}) + "\\n")
database = open(os.path.join(os.environ["RUNNER_TEMP"], "build.db"), "w")
try:
    fcntl.flock(database, fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError:
    print("error: unable to attach DB: error: accessing build database: database is locked")
    sys.exit("error: no tests found; create a target in the 'Tests' directory")
if fake("FAKE_STUCK"):
    time.sleep(600)
time.sleep(0.3)
database.close()
if fake("FAKE_NEVER"):
    sys.exit("error: it ended before its tests")
helper = subprocess.Popen([os.path.join(os.path.dirname(os.path.abspath(__file__)), "swiftpm-testing-helper"), "60"])
atexit.register(helper.kill)
if "FAKE_SIDE" in os.environ:
    side = os.environ["FAKE_SIDE"]
    there = lambda kind: {name for name in os.listdir(side) if name.startswith(kind)}
    open(os.path.join(side, f"began {part}"), "w").write(str(os.getpid()))
    until = time.monotonic() + 30
    while part.startswith("sound-") and len(there("began")) < plan["sounds"] and time.monotonic() < until:
        time.sleep(0.05)
    until = time.monotonic() + 4
    while part.startswith("sound-") and not there("began other") and time.monotonic() < until and not fake("FAKE_HANG"):
        time.sleep(0.05)
    if part.startswith("sound-") and there("began other") or len(there("began sound-")) < plan["sounds"]:
        sys.exit("The sound parts didn't run side by side, or something ran beside them")
    if not part.startswith("sound-") and len(there("ended sound-")) < plan["sounds"]:
        sys.exit("A sound part was still running")
if fake("FAKE_HANG"):
    time.sleep(600)
if fake("FAKE_CRASH"):
    if "RECALL_EXIT_TRACE" in os.environ:
        open(os.environ["RECALL_EXIT_TRACE"], "w").write("aCallThatEndedIt")
    reports = os.path.join(os.environ["HOME"], "Library/Logs/DiagnosticReports")
    os.makedirs(reports, exist_ok=True)
    open(os.path.join(reports, "fake.ips"), "w").write("aCrashReport")
    sys.exit(3)
only, never = value("--filter"), value("--skip")
ran = [n for n in plan["listed"] if (not only or re.search(only, n)) and not (never and re.search(never, n))]
ran = [n for n in ran if n != os.environ.get("FAKE_LOST")]
with open(report.replace(".xml", "-swift-testing.xml") if report else os.devnull, "w") as file:
    file.write("<testsuites><testsuite>")
    for name in ran:
        name = re.sub(r"(?<=\\))/\\w+[.]swift:\\d+:\\d+$", "", name)
        suite, test = name.replace("/", ".").rsplit(".", 1)
        file.write(f"<testcase classname={quoteattr(suite)} name={quoteattr(test)} />")
        for line in plan["said"].get(name, []):
            if line != os.environ.get("FAKE_UNSAID"):
                print(f"\\u2714 {line} after 0.1 seconds.")
    file.write("</testsuite></testsuites>")
print(end=fake("FAKE_GLUED") or "")
for _ in range(int(fake("FAKE_SUMMARIES") or 1)):
    print(f"\\u2714 Test run with {len(ran)} tests in 3 suites passed after 0.1 seconds.")
if "FAKE_SIDE" in os.environ:
    time.sleep(0.3)
    open(os.path.join(side, f"ended {part}"), "w").close()
sys.exit(int(fake("FAKE_CODE") or 0))
"""
SOUNDS = [run for run in RUNS if run.name.startswith("sound-")]


def results():
    found = {mac: {"versions": dict(VERSIONS), "runs": {}} for mac in MACS}
    for run in RUNS:
        names = parts.chosen(run, NAMES)
        found[run.mac]["runs"][run.name] = {
            "counted": len(names), "ends": ["passed"], "failed": 0, "names": names,
            "seconds": 1, "skipped": [], "unsaid": [],
        }
    return found


class Division(unittest.TestCase):
    def problems(self, listed=LISTED, runs=RUNS, lines=LINES, modules=MODULES):
        return parts.division_problems(listed, runs, GROUPS, lines, modules)

    def changed(self, name, **values):
        return [run._replace(**values) if run.name == name else run for run in RUNS]

    def test_every_test_is_in_one_part_and_every_line_is_looked_for_once(self):
        self.assertEqual(self.problems(), [])

    def test_a_test_in_no_part_is_red(self):
        run = next(run for run in RUNS if run.name == "older")
        found = self.problems(runs=self.changed("older", only="exactFrameRejectsInconsistentClocks"))
        lost = [name for name in parts.chosen(run, NAMES) if "exactFrameRejects" not in name]
        self.assertTrue(lost)
        for name in lost:
            self.assertIn(f"In no part: {name}", found)

    def test_a_test_in_two_parts_is_red(self):
        run = next(run for run in RUNS if run.name == "older")
        found = self.problems(runs=[*RUNS, run._replace(name="again")])
        self.assertIn(f"In 2 parts: {parts.chosen(run, NAMES)[0]}", found)

    def test_an_empty_part_is_red(self):
        self.assertIn("Empty part: older", self.problems(runs=self.changed("older", only="NoSuchTest")))

    def test_a_suite_in_two_parts_is_red(self):
        first, second = "RecallAudioTests.BTests/aTest()", "RecallAudioTests.BTests/zTest()"
        self.assertEqual(self.problems([*LISTED, first, second]), [])
        last = SOUNDS[-1]
        runs = self.changed(last.name, never=re.escape(first))
        found = self.problems([*LISTED, first, second], [*runs, last._replace(name="sound-9", only=re.escape(first))])
        self.assertEqual(found, ["Suite in several parts: RecallAudioTests.BTests"])

    def test_all_sound_parts_share_one_mac(self):
        self.assertGreater(len(SOUNDS), 1)
        self.assertEqual(len({run.mac for run in SOUNDS}), 1)
        names = [name for name in NAMES if name.startswith("RecallAudioTests.")]
        self.assertEqual(sorted(names), sorted(name for run in SOUNDS for name in parts.chosen(run, NAMES)))

    def test_a_part_of_the_wrong_group_is_red(self):
        found = self.problems(runs=self.changed("sound-1", group="app"))
        self.assertTrue(any(p.startswith("Not divided like the group serial") for p in found))
        self.assertIn("Unknown or missing group: other", self.problems(runs=self.changed("older", group="other")))

    def test_a_target_without_tests_or_an_empty_list_is_red(self):
        self.assertIn("No tests found in RecallNewTests", self.problems(modules=MODULES | {"RecallNewTests"}))
        self.assertTrue(self.problems(listed=[]))

    def test_a_line_that_nobody_can_say_is_red(self):
        for line in ("Test aTestThatIsGone() passed", "Suite GoneTests passed", "something else"):
            self.assertIn(f"Not looked for exactly once: {line}", self.problems(lines=[*LINES, line]))

    def test_one_name_in_two_targets_is_two_tests_but_twice_in_one_is_red(self):
        again = "RecallStorageTests.theKeyKeepsItsAccount()/OtherTests.swift:9:2"
        for listed in (LISTED + [again], LISTED + PLACED[:1], [*LISTED[:-2], PLACED[1], again]):
            self.assertTrue(any(p.startswith("Listed twice") for p in self.problems(listed)))
        for lost in PLACED:
            self.assertTrue(self.problems([name for name in LISTED if name != lost]))
        self.assertTrue(self.problems([*LISTED[:-1], NAMES[-1]]))

    def test_only_a_whole_place_after_a_test_is_taken_off(self):
        for name in (
            "RecallKitTests.aTest()/File.swift", "RecallKitTests.aTest()/File.swift:1",
            "RecallKitTests.File.swift:1:2", "RecallKitTests.aTest()/folder/File.swift:1:2",
        ):
            self.assertEqual(parts.plain([name]), [name])

    def test_the_main_tests_come_last_because_their_freeze_watch_runs_until_the_end(self):
        for mac in MACS:
            groups = [run.group for run in RUNS if run.mac == mac]
            self.assertNotIn("main", groups[:-1])


class Workflow(unittest.TestCase):
    text = (ROOT / ".github/workflows/ci.yml").read_text()

    def test_the_workflow_starts_every_mac_once(self):
        started = re.findall(r"^        mac: \[(.*)\]$", self.text, re.M)
        self.assertEqual([macs.split(", ") for macs in started], [MACS])

    def test_main_relies_only_on_checks_with_every_part(self):
        jobs = {"quick", "build", "build-lint-test", *[f"tests ({mac})" for mac in MACS]}
        self.assertEqual(ci_tested.PARTS, jobs)

    def test_the_result_waits_for_every_job(self):
        jobs = re.findall(r"^  ([\w-]+):$", self.text.split("\njobs:\n")[1], re.M)
        needs = re.search(r"  build-lint-test:\n    if: always\(\)\n    needs: \[(.*)\]\n", self.text)
        self.assertEqual(set(needs[1].split(", ")), set(jobs) - {"build-lint-test"})

    def test_a_build_comes_only_from_the_same_run(self):
        self.assertNotRegex(self.text, r"run-id|github-token|pull_request_target|workflow_run")

    def commands(self, job):
        block = re.search(rf"^  {job}:\n((?:    .*\n|\n)*)", self.text, re.M)[1]
        found = []
        for step in re.split(r"^      - ", block, flags=re.M)[1:]:
            run = re.search(r"^        run: (.*(?:scripts/ci\.sh|scripts/ci_parts\.py) .*)$", step, re.M)
            if run:
                condition = re.search(r"^        if: (.*)$", step, re.M)
                found.append((run[1], condition and condition[1]))
        return found

    def test_no_step_with_a_proof_or_tests_is_missing_or_optional(self):
        fresh = "steps.tested.outputs.run == ''"
        proof = "/usr/bin/python3 -IB scripts/ci_parts.py"
        self.assertEqual(self.commands("quick"), [("scripts/ci.sh quick", fresh)])
        self.assertEqual(self.commands("build"), [("scripts/ci.sh build", fresh), (f"{proof} list", fresh)])
        self.assertEqual(self.commands("tests"), [
            (f"{proof} same", None), ('scripts/ci.sh "mac-$MAC"', None),
            (f'{proof} check "$MAC"', None), ("scripts/ci.sh mcp", f"matrix.mac == '{MACS[0]}'"),
        ])
        self.assertEqual(self.commands("build-lint-test"), [("python3 -IB scripts/ci_parts.py finish", None)])

    def test_only_the_record_for_main_may_fail_quietly(self):
        quiet = re.findall(r"- name: (.*)\n(?:        .*\n)*?        continue-on-error:", self.text)
        self.assertEqual(quiet, ["Record the tested files"])
        self.assertEqual(self.text.count("continue-on-error"), 1)
        self.assertNotIn("||", self.text)


class Finish(unittest.TestCase):
    def problems(self, found, whole=WHOLE):
        return parts.tests_problems(whole, found, RUNS, GROUPS, LINES, MODULES)

    def test_all_parts_pass(self):
        self.assertEqual(self.problems(results()), [])

    def test_a_missing_part_or_list_is_red(self):
        for mac in MACS:
            self.assertIn(f"Mac {mac} left no result", self.problems({**results(), mac: None}))
        for whole in (None, {**WHOLE, "names": []}):
            self.assertTrue(self.problems(results(), whole))

    def test_one_missing_and_one_double_test_do_not_cancel_out(self):
        for run in RUNS:
            found = results()
            ran = found[run.mac]["runs"][run.name]["names"]
            lost, ran[0] = ran[0], ran[1]
            problems = self.problems(found)
            self.assertIn(f"Never ran: {lost}", problems)
            self.assertIn(f"Ran too often or isn't listed: {ran[1]}", problems)

    def test_a_wrong_run_is_red(self):
        run = RUNS[-1]
        wrong = {"counted": 0, "ends": [], "failed": 1, "names": [], "unsaid": ["Test x() passed"]}
        for key, value in [*wrong.items(), ("ends", ["failed"]), ("ends", ["passed", "passed"])]:
            found = results()
            found[run.mac]["runs"][run.name][key] = value
            self.assertTrue(self.problems(found), key)
        found = results()
        del found[run.mac]["runs"][run.name]
        self.assertTrue(self.problems(found))

    def test_another_mac_or_other_files_are_red(self):
        for key in EXACT:
            for value in ("different", "", None):
                found = copy.deepcopy(results())
                found[MACS[-1]]["versions"][key] = value
                self.assertTrue(self.problems(found), key)

    def test_only_another_major_macos_is_red(self):
        for version, red in {
            "26.7.2 25G300": False, "26.8 25H1": False, "27.0 26A1": True, "2.7.3 1A1": True, "": True, None: True,
        }.items():
            found = copy.deepcopy(results())
            found[MACS[-1]]["versions"]["macOS"] = version
            self.assertEqual(bool(self.problems(found)), red, version)


class Jobs(unittest.TestCase):
    def test_what_may_pass(self):
        release = {**MAIN, "REF": "refs/heads/release/1.0"}
        for env in (JOBS, MAIN, release, SKIPPED, {**MAIN, "QUICK_REUSED": "7"}):
            self.assertEqual(parts.job_problems(env), [])

    def test_every_job_must_end_as_expected(self):
        for env in (JOBS, MAIN, SKIPPED):
            for job in ("QUICK", "BUILD", "TESTS", "PACKAGE"):
                for result in {"success", "failure", "cancelled", "skipped", ""} - {env[job]}:
                    self.assertTrue(parts.job_problems({**env, job: result}), (job, result))

    def test_only_main_can_rely_on_an_earlier_run(self):
        for change in ({"REF": "refs/heads/release/1.0"}, {"EVENT": "pull_request", "PACKAGE": "skipped"}):
            for reused in ("QUICK_REUSED", "BUILD_REUSED"):
                other = {"QUICK_REUSED": "", "BUILD_REUSED": "", reused: "7"}
                self.assertTrue(parts.job_problems({**SKIPPED, **change, **other}))

    def test_the_files_must_be_known_and_the_same(self):
        for trees in (("a" * 40, "b" * 40), ("", ""), ("x", "x")):
            change = dict(zip(("QUICK_TREE", "BUILD_TREE"), trees))
            self.assertTrue(parts.job_problems({**JOBS, **change}))


class WithAFakeSwift(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = pathlib.Path(temporary.name)
        (self.root / "plan.json").write_text(json.dumps({"listed": LISTED, "said": SAID, "sounds": len(SOUNDS)}))
        (self.root / "fake.py").write_text(FAKE_SWIFT)
        self.tool("swift", (
            'if [ "$1" = --version ]; then echo "${FAKE_SWIFT:-Swift 6.3.3}"; '
            'echo "Target: arm64-apple-macosx${FAKE_MACOS:-26.7.3}"; exit; fi\n'
            f'exec "{sys.executable}" -I "{self.root}/fake.py" "$@"'
        ))
        (self.root / "swiftpm-testing-helper").symlink_to("/bin/sleep")
        self.tool("xcodebuild", 'echo "${FAKE_XCODE:-Xcode 26.6}"')
        self.tool("sw_vers", 'echo "${FAKE_MACOS:-26.7.3}"')
        self.tool("sudo", 'shift; exec "$@"')
        self.tool("log", "echo aLineFromMacOS")
        self.tree = subprocess.run(
            ["git", "rev-parse", "HEAD^{tree}"], check=True, stdout=subprocess.PIPE, text=True
        ).stdout.strip()
        self.assertEqual(self.do("list")[0], 0)

    def tool(self, name, body):
        (self.root / name).write_text(f"#!/bin/sh\n{body}\n")
        (self.root / name).chmod(0o755)

    def start(self, command, folder, **more):
        env = {
            **os.environ, "PATH": f"{self.root}:{os.environ['PATH']}", "RUNNER_TEMP": str(folder),
            "FAKE_PLAN": str(self.root / "plan.json"), "GITHUB_ACTIONS": "", **more,
        }
        done = subprocess.run(
            command, cwd=ROOT, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True
        )
        return done.returncode, done.stdout

    def do(self, *words, folder=None, **more):
        return self.start([sys.executable, "-IB", "scripts/ci_parts.py", *words], folder or self.root, **more)

    def on_a_mac(self, mac, **more):
        folder = self.root / f"mac-{mac}"
        (folder / "parts").mkdir(parents=True)
        (folder / "parts/all.json").write_text((self.root / "parts/all.json").read_text())
        steps = [self.do("same", folder=folder), self.start(["scripts/ci.sh", f"mac-{mac}"], folder, **more)]
        steps.append(self.do("check", mac, folder=folder))
        result = folder / f"parts/mac-{mac}.json"
        if result.exists():
            (self.root / f"parts/mac-{mac}.json").write_text(result.read_text())
        return steps

    def on_all_macs(self, **more):
        with concurrent.futures.ThreadPoolExecutor(4) as pool:
            return dict(zip(MACS, pool.map(lambda mac: self.on_a_mac(mac, **more), MACS)))

    def finish(self, **more):
        env = {**JOBS, "QUICK_TREE": self.tree, "BUILD_TREE": self.tree, **more}
        self.addCleanup(lambda: (ROOT / "tested.txt").unlink(missing_ok=True))
        return self.do("finish", GITHUB_STEP_SUMMARY=str(self.root / "summary.md"), **env)

    def test_from_the_list_to_the_result(self):
        for mac, steps in self.on_all_macs().items():
            for code, text in steps:
                self.assertEqual(code, 0, (mac, text))
        code, text = self.finish()
        self.assertEqual(code, 0, text)
        self.assertEqual((ROOT / "tested.txt").read_text().strip(), self.tree)
        (ROOT / "tested.txt").unlink()
        code, text = self.finish(QUICK="failure")
        self.assertNotEqual(code, 0, text)
        self.assertFalse((ROOT / "tested.txt").exists())

    def test_a_test_that_swift_leaves_out_is_red(self):
        lost = "RecallAppTests.QTests/bTest()"
        home = next(run.mac for run in RUNS if lost in parts.chosen(run, NAMES))
        for mac, steps in self.on_all_macs(FAKE_LOST=lost).items():
            self.assertEqual(steps[2][0] != 0, mac == home, steps[2][1])
        code, text = self.finish()
        self.assertNotEqual(code, 0)
        self.assertIn(f"Never ran: {lost}", text)

    def test_a_line_that_is_not_said_is_red(self):
        line = LINES[0]
        home = next(run.mac for run in RUNS if named_test(line) in parts.chosen(run, NAMES))
        steps = self.on_a_mac(home, FAKE_UNSAID=line)
        self.assertNotEqual(steps[2][0], 0)
        self.assertIn(f"doesn't say: {line}", steps[2][1])

    def each(self, runs, **more):
        def start(run):
            folder = self.root / f"only-{run.name}"
            folder.mkdir()
            done = self.start(["scripts/ci.sh", f"mac-{run.mac}"], folder, FAKE_PART=run.name, **more)
            return run, folder, *done

        with concurrent.futures.ThreadPoolExecutor(4) as pool:
            return list(pool.map(start, runs))

    def test_a_part_that_only_ends_badly_is_red(self):
        for run, folder, code, text in self.each(RUNS, FAKE_CODE="1"):
            self.assertNotEqual(code, 0, run.name)
            self.assertRegex((folder / f"{run.name}.log").read_text(), "Test run with .* passed after")
            self.assertTrue((folder / f"{run.name}-swift-testing.xml").exists())
            self.assertNotIn("ended before their summary", text)

    def recorded(self, *words):
        folder = self.root / "-".join(words)
        folder.mkdir()
        code, text = self.start(["scripts/ci.sh", *words], folder, FAKE_RECORD=str(folder / "record"))
        self.assertEqual(code, 0, text)
        found = {}
        for line in (folder / "record").read_text().splitlines():
            call = json.loads(line)
            words, chosen = call["words"], {}
            for key in ("--xunit-output", "--filter", "--skip"):
                if key in words:
                    place = words.index(key)
                    chosen[key] = words[place + 1]
                    del words[place:place + 2]
            env = {
                key: value.replace(str(folder), "") for key, value in call["env"].items()
                if key not in ("FAKE_RECORD", "SHLVL", "_", "__CF_USER_TEXT_ENCODING")
            }
            if "RECALL_EXIT_TRACE" in env:
                self.assertRegex(env["RECALL_EXIT_TRACE"], r"^/app-tests-began\.\w+\.exit$")
                env["RECALL_EXIT_TRACE"] = "set"
            self.assertNotIn(call["part"], found)
            found[call["part"]] = (words, env)
        return found

    def test_every_part_runs_like_its_group(self):
        with concurrent.futures.ThreadPoolExecutor(4) as pool:
            groups = dict(zip(
                [group.group for group in GROUPS],
                pool.map(lambda group: self.recorded(group.group)[""], GROUPS),
            ))
            divided = {}
            for found in pool.map(lambda mac: self.recorded(f"mac-{mac}"), MACS):
                divided.update(found)
        self.assertEqual(set(divided), {run.name for run in RUNS})
        for run in RUNS:
            words, env = groups[run.group]
            if run in SOUNDS:
                words = [*words[:2], "--ignore-lock", *words[2:]]
            self.assertEqual(divided[run.name], (words, env), run.name)
        limit = "SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH"
        for group, (words, env) in groups.items():
            alone = [] if group == "main" else ["--no-parallel"]
            self.assertEqual(words, ["test", "--skip-build", *alone])
            self.assertEqual(env.get(limit), "8" if group == "main" else None)
            self.assertEqual("RECALL_EXIT_TRACE" in env, group == "app")

    def side(self, name):
        folder = self.root / name
        folder.mkdir()
        return folder

    def test_sound_parts_run_side_by_side_and_nothing_else_beside_them(self):
        side = self.side("side")
        for code, text in self.on_a_mac(SOUNDS[0].mac, FAKE_SIDE=str(side)):
            self.assertEqual(code, 0, text)
            for run in SOUNDS if "ended with" in text else []:
                self.assertIn(f"{run.name} ended with 0", text)
        ended = {path.name for path in side.iterdir() if path.name.startswith("ended ")}
        self.assertEqual(ended, {f"ended {run.name}" for run in RUNS if run.mac == SOUNDS[0].mac})

    def gone(self, side):
        for path in side.glob("began *"):
            until = time.monotonic() + 20
            while time.monotonic() < until:
                try:
                    os.kill(int(path.read_text()), 0)
                except ProcessLookupError:
                    break
                time.sleep(0.05)
            else:
                self.fail(f"{path.name} is still running")

    def test_a_sound_part_that_hangs_is_stopped_and_red(self):
        def start(run):
            side, folder = self.side(f"side-{run.name}"), self.side(f"hang-{run.name}")
            began = time.monotonic()
            code, text = self.start(
                ["scripts/ci.sh", f"mac-{run.mac}"], folder,
                FAKE_PART=run.name, FAKE_HANG="1", FAKE_SIDE=str(side), SOUND_LIMIT="12",
            )
            return run, side, code, text, time.monotonic() - began

        with concurrent.futures.ThreadPoolExecutor(2) as pool:
            for run, side, code, text, seconds in pool.map(start, (SOUNDS[0], SOUNDS[-1])):
                self.assertNotEqual(code, 0)
                self.assertLess(seconds, 60)
                self.assertRegex(text, "Sound tests stopped after 12 seconds|was stopped, because its tests had not started")
                self.assertIn(f"{run.name} ended with 137", text)
                self.assertFalse((side / "began other").exists())
                self.gone(side)

    def test_a_sound_part_that_ends_or_hangs_before_its_tests_is_red_and_the_others_run(self):
        def start(case):
            run, change = case
            side = self.side(f"early-{run.name}-{next(iter(change))}")
            code, text = self.start(["scripts/ci.sh", f"mac-{run.mac}"], side, FAKE_PART=run.name, **change)
            return run, change, side, code, text

        stuck = {"FAKE_STUCK": "1", "SOUND_START_LIMIT": "12"}
        cases = [(run, change) for run in (SOUNDS[0], SOUNDS[-1]) for change in (stuck, {"FAKE_NEVER": "1"})]
        with concurrent.futures.ThreadPoolExecutor(4) as pool:
            for run, change, side, code, text in pool.map(start, cases):
                self.assertNotEqual(code, 0, text)
                self.assertIn(f"{run.name} ended with {137 if change is stuck else 1}", text)
                self.assertEqual(f"{run.name} was stopped, because its tests had not started" in text, change is stuck)
                self.assertFalse((side / "other.log").exists())
                for other in SOUNDS:
                    self.assertEqual(f"{other.name} ended with 0" in text, other != run, text)

    def test_sound_parts_that_come_last_are_waited_for(self):
        text = (ROOT / "scripts/ci.sh").read_text()
        rows = re.findall(r'^  "\$each" .*\n', text, re.M)
        sounds = [row for row in rows if " sound-" in row]
        self.assertEqual(len(sounds), len(SOUNDS))
        for row in sounds:
            text = text.replace(row, "")
        last = [row for row in rows if row not in sounds][-1]
        self.side("scripts")
        script = self.root / "scripts/ci.sh"
        script.write_text(text.replace(last, last + "".join(sounds)))
        script.chmod(0o755)
        for number, red in (("0", False), ("1", True)):
            code, shown = self.start(
                [str(script), f"mac-{SOUNDS[0].mac}"], self.side(f"last-{number}"),
                FAKE_PART=SOUNDS[-1].name, FAKE_CODE=number,
            )
            self.assertEqual(code != 0, red, shown)
            for run in SOUNDS:
                self.assertIn(f"{run.name} ended with {number if run == SOUNDS[-1] else 0}", shown)

    def test_stopping_the_script_stops_its_sound_parts(self):
        side, folder = self.side("side"), self.side("stopped")
        env = {
            **os.environ, "PATH": f"{self.root}:{os.environ['PATH']}", "RUNNER_TEMP": str(folder),
            "FAKE_PLAN": str(self.root / "plan.json"), "FAKE_HANG": "1", "FAKE_SIDE": str(side),
        }
        script = subprocess.Popen(
            ["scripts/ci.sh", f"mac-{SOUNDS[0].mac}"], cwd=ROOT, env=env,
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        until = time.monotonic() + 30
        while len(list(side.glob("began *"))) < len(SOUNDS) and time.monotonic() < until:
            time.sleep(0.05)
        script.send_signal(signal.SIGTERM)
        self.assertNotEqual(script.wait(30), 0)
        self.assertEqual(len(list(side.glob("began *"))), len(SOUNDS))
        self.gone(side)

    def test_an_app_part_that_ends_early_says_why(self):
        apps = [run for run in RUNS if run.group == "app"]
        self.assertTrue(apps)
        report = {"GITHUB_ACTIONS": "true", "REPORT_WAIT": "0", "HOME": str(self.root / "home")}
        for run, _, code, text in self.each(apps, FAKE_CRASH="1", **report):
            self.assertNotEqual(code, 0, run.name)
            for said in (
                "swift test exited with 3", "aCallThatEndedIt", "Report fake.ips", "aCrashReport", "aLineFromMacOS",
            ):
                self.assertIn(said, text, run.name)

    def test_one_summary_counts_even_after_text_without_a_line_break(self):
        for text, summaries, red in (("printed by a test", "1", False), ("", "2", True)):
            steps = self.on_a_mac(MACS[-1], FAKE_GLUED=text, FAKE_SUMMARIES=summaries)
            self.assertEqual([step[0] for step in steps[:2]], [0, 0], steps[1][1])
            self.assertEqual(steps[2][0] != 0, red, steps[2][1])
            shutil.rmtree(self.root / f"mac-{MACS[-1]}")

    def test_a_mac_with_another_update_passes_and_with_another_xcode_stops(self):
        code, text = self.do("same", FAKE_MACOS="26.7.2")
        self.assertEqual(code, 0, text)
        self.assertIn("::notice::Built on macOS 26.7.3 26.7.3, tested here on 26.7.2 26.7.2", text)
        self.assertNotIn("::notice::", self.do("same")[1])
        for change in ({"FAKE_MACOS": "27.0"}, {"FAKE_XCODE": "Xcode 26.7"}, {"FAKE_SWIFT": "Swift 6.4"}):
            self.assertNotEqual(self.do("same", **change)[0], 0, change)

    def test_a_mac_nobody_planned_is_red(self):
        self.assertNotEqual(self.start(["scripts/ci.sh", "mac-z"], self.root)[0], 0)
        self.assertNotEqual(self.do("check", "z")[0], 0)

    def test_nothing_at_all_is_red(self):
        for mac in ("all", *MACS):
            (self.root / f"parts/{mac}.json").unlink(missing_ok=True)
        self.assertNotEqual(self.finish()[0], 0)


if __name__ == "__main__":
    unittest.main()
