import collections
import copy
import json
import os
import pathlib
import subprocess
import sys
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
os.chdir(ROOT)

import build_once as once

NAMES = [
    "RecallCoreTests.aWordIsKept()",
    "RecallKitTests.PeerTests/aCallArrives(kind:)",
    "RecallKitTests.updateProcessHealthRejectsCallBeforeStop()",
    "RecallServerTests.MCPVisualTests/aPictureIsShared()",
    "RecallAppTests.timelineZoomKeepsTheDefaultScrubAndExactEdges()",
    "RecallStorageTests.LegacyFrameTests/anOldFrameOpens()",
    "RecallScreenTests.exactFrameRejectsInconsistentClocks()",
    *[f"RecallAudioTests.{letter}Tests/sound()" for letter in "ACLMPRSTZ"],
    *[f"RecallAudioTests.{letter}Sound()" for letter in "abcdefghijklmnopqrstuvwxyz"],
    *[f"RecallAppTests.{letter}Tests/screen(style:)" for letter in "ACDFMOSVZ"],
    *[f"RecallAppTests.{letter}Screen()" for letter in "abcdefghijklmnopqrstuvwxyz"],
]
VERSIONS = {key: "same" for key in once.SAME}
RUNS = once.division(once.groups())
EXPECTED = {
    group: sum(len(once.chosen(run, NAMES)) for run in RUNS if run.group == group)
    for group in once.EXPECTED
}
FAKE_SWIFT = """
import json, os, re, sys
from xml.sax.saxutils import quoteattr
words = sys.argv[1:]
value = lambda key: words[words.index(key) + 1] if key in words else None
names = json.load(open(os.environ["FAKE_NAMES"]))
if words[:2] == ["test", "list"]:
    print("\\n".join(["Building for debugging...", *names]))
    sys.exit()
only, skip = value("--filter"), value("--skip")
ran = [n for n in names if (not only or re.search(only, n)) and not (skip and re.search(skip, n))]
ran = [n for n in ran if n != os.environ.get("FAKE_LOST")]
with open(value("--xunit-output").replace(".xml", "-swift-testing.xml"), "w") as file:
    file.write("<testsuites><testsuite>")
    for name in ran:
        suite, test = name.replace("/", ".").rsplit(".", 1)
        file.write(f"<testcase classname={quoteattr(suite)} name={quoteattr(test)} />")
    file.write("</testsuite></testsuites>")
print(f"\\u2714 Test run with {len(ran)} tests in 3 suites passed after 0.1 seconds.")
"""


def results():
    parts = {part: {"versions": dict(VERSIONS), "seconds": {}, "runs": {}} for part in once.PARTS}
    for run in RUNS:
        names = once.chosen(run, NAMES)
        parts[run.part]["runs"][run.name] = {
            "code": 0, "counted": len(names), "ends": ["passed"], "failed": 0,
            "names": names, "seconds": 1, "skipped": [],
        }
    return parts


class Division(unittest.TestCase):
    def problems(self, names=NAMES, runs=RUNS, expected=EXPECTED):
        return once.division_problems(names, runs, expected)

    def changed(self, name, **values):
        return [run._replace(**values) if run.name == name else run for run in RUNS]

    def test_every_test_is_in_one_part(self):
        self.assertEqual(self.problems(), [])
        self.assertEqual({run.part for run in RUNS}, set(once.PARTS))

    def test_the_parts_are_the_groups_of_the_usual_check(self):
        groups = once.groups()
        others = f"{groups['probes']}|{groups['legacy']}"
        usual = {
            "main": once.Run("", "", "", None, f"{others}|{groups['app']}", True),
            "one at a time": once.Run("", "", "", groups["probes"], None, False),
            "older frames": once.Run("", "", "", groups["legacy"], None, False),
            "app": once.Run("", "", "", groups["app"], others, False),
        }
        for group, run in usual.items():
            divided = [name for part in RUNS if part.group == group for name in once.chosen(part, NAMES)]
            self.assertEqual(sorted(divided), sorted(once.chosen(run, NAMES)))

    def test_suites_stay_together(self):
        names = [f"Recall{kind}Tests.{first}Tests/{test}()" for kind in ("App", "Audio")
                 for first in "ABCDEFGHIJKLMNOPQRSTUVWXYZ" for test in "abcdefghijklmnopqrstuvwxyz"]
        homes = collections.defaultdict(set)
        for run in RUNS:
            for name in once.chosen(run, names):
                homes[name.split("/")[0]].add(run.name)
        self.assertEqual({len(home) for home in homes.values()}, {1})

    def test_a_test_in_no_part_is_red(self):
        found = self.problems(runs=self.changed("sound-3", only=r"^RecallAudioTests\.[b]"))
        self.assertIn("In no part: RecallAudioTests.cSound()", found)

    def test_a_test_in_two_parts_is_red(self):
        found = self.problems(runs=self.changed("sound-2", only=r"^RecallAudioTests\.[aCLPRehikmnruw]"))
        self.assertIn("In 2 parts: RecallAudioTests.aSound()", found)

    def test_an_empty_part_is_red(self):
        found = self.problems(runs=self.changed("older", only="NothingIsCalledThis"))
        self.assertIn("Empty part: older", found)

    def test_a_missing_mac_is_red(self):
        found = self.problems(runs=[run for run in RUNS if run.part != "C"])
        self.assertIn("No tests for Mac C", found)

    def test_a_test_listed_twice_or_an_unexpected_total_is_red(self):
        self.assertIn(f"Listed twice: {NAMES[0]}", self.problems(names=NAMES + NAMES[:1]))
        self.assertTrue(self.problems(names=NAMES[1:]))
        self.assertTrue(self.problems(names=[]))


class Finish(unittest.TestCase):
    def problems(self, parts, build="success", tests="success", names=NAMES):
        built = {"names": names, "versions": VERSIONS}
        return once.final_problems(built, parts, RUNS, EXPECTED, {"build": build, "tests": tests})

    def test_all_parts_pass(self):
        self.assertEqual(self.problems(results()), [])

    def test_a_missing_failed_skipped_or_cancelled_part_is_red(self):
        for part in once.PARTS:
            left = results()
            del left[part]
            self.assertIn(f"Mac {part} left no result", self.problems(left))
        for result in ("failure", "skipped", "cancelled", ""):
            self.assertTrue(self.problems(results(), tests=result))
            self.assertTrue(self.problems(results(), build=result))
        self.assertTrue(self.problems(results(), names=[]))

    def test_one_missing_and_one_double_test_do_not_cancel_out(self):
        parts = results()
        ran = parts["B"]["runs"]["sound-1"]["names"]
        lost, ran[0] = ran[0], ran[1]
        found = self.problems(parts)
        self.assertIn(f"Never ran: {lost}", found)
        self.assertIn(f"Ran 2 times: {ran[1]}", found)

    def test_a_run_that_is_wrong_is_red(self):
        for key, value in {
            "code": 1, "counted": 0, "ends": [], "failed": 1, "names": [],
        }.items():
            parts = results()
            parts["D"]["runs"]["other"][key] = value
            self.assertTrue(self.problems(parts), key)
        parts = results()
        del parts["D"]["runs"]["older"]
        self.assertTrue(self.problems(parts))

    def test_another_mac_or_tree_is_red(self):
        for key in once.SAME:
            parts = copy.deepcopy(results())
            parts["C"]["versions"][key] = "different"
            self.assertTrue(self.problems(parts), key)


class WithAFakeSwift(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        root = pathlib.Path(self.temporary.name)
        (root / "names.json").write_text(json.dumps(NAMES))
        (root / "swift.py").write_text(FAKE_SWIFT)
        (root / "swift").write_text(f'#!/bin/sh\nexec "{sys.executable}" -I "{root}/swift.py" "$@"\n')
        (root / "swift").chmod(0o755)
        (root / "start.py").write_text(
            f"import sys\nsys.path.insert(0, {str(ROOT / 'scripts')!r})\nimport build_once as once\n"
            f"once.EXPECTED = {EXPECTED!r}\nonce.versions = lambda: {VERSIONS!r}\nonce.main(sys.argv[1:])\n"
        )
        self.root = root

    def run_once(self, *words, **more):
        return subprocess.run(
            [sys.executable, "-B", str(self.root / "start.py"), *words],
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, cwd=ROOT,
            env={
                **os.environ, "PATH": f"{self.root}:{os.environ['PATH']}", "RUNNER_TEMP": str(self.root),
                "FAKE_NAMES": str(self.root / "names.json"), "BUILD": "success", "TESTS": "success",
                "GITHUB_STEP_SUMMARY": str(self.root / "summary.md"), **more,
            },
        )

    def prepare(self):
        for words in (["versions", "build"], ["list"], *[["versions", part] for part in once.PARTS]):
            done = self.run_once(*words)
            self.assertEqual(done.returncode, 0, done.stdout)

    def test_from_the_list_to_the_result(self):
        self.prepare()
        for part in once.PARTS:
            for word in ("began", "ended"):
                self.assertEqual(self.run_once(word, part, "unpack").returncode, 0)
            done = self.run_once("tests", part)
            self.assertEqual(done.returncode, 0, done.stdout)
        done = self.run_once("finish")
        self.assertEqual(done.returncode, 0, done.stdout)
        self.assertIn(f"Total: {len(NAMES)} of {len(NAMES)} tests", done.stdout)
        self.assertIn("Result: PASSED", (self.root / "summary.md").read_text())

    def test_a_test_that_swift_leaves_out_is_red(self):
        self.prepare()
        for part in once.PARTS:
            done = self.run_once("tests", part, FAKE_LOST="RecallAppTests.bScreen()")
            self.assertEqual(done.returncode != 0, part == "C", done.stdout)
        done = self.run_once("finish")
        self.assertNotEqual(done.returncode, 0)
        self.assertIn("Never ran: RecallAppTests.bScreen()", done.stdout)

    def test_nothing_at_all_is_red(self):
        self.assertNotEqual(self.run_once("finish", BUILD="cancelled", TESTS="skipped").returncode, 0)


if __name__ == "__main__":
    unittest.main()
