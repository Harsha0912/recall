import concurrent.futures
import itertools
import json
import os
import pathlib
import re
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
GROUPS = {"main", "serial", "legacy", "app"}
FAKE_SWIFT = """#!/usr/bin/python3 -I
import json, os, sys
with open(os.environ["RECORD"], "a") as record:
    record.write(json.dumps(sys.argv[1:]) + "\\n")
sys.exit(1)
"""


ORDER = {
    "app-and-audio": ["quick", "restore", "build", "serial", "app"],
    "others": ["restore", "build", "main", "serial", "legacy", "mcp"],
}
IDLE = "steps.tested.outputs.run == ''"
PUSH = "github.event_name == 'push'"
LOOKUP = """      - name: Check whether these exact files already passed
        id: tested
        if: github.event_name == 'push'
        timeout-minutes: 3
        env:
          GH_TOKEN: ${{ github.token }}
        run: /usr/bin/python3 -IB scripts/ci_tested.py"""


def keys(block, indent):
    found = re.findall(rf"^ {{{indent}}}([\w-]+):(.*)$", block, re.M)
    return {name: value.strip() for name, value in found}


def workflow():
    text = (ROOT / ".github/workflows/ci.yml").read_text()
    head, body = text.split("\njobs:\n", 1)
    blocks = re.split(r"\n(?=  [\w-]+:\n)", "\n" + body)[1:]
    return head, {block.split(":", 1)[0].strip(): block for block in blocks}


def steps(block):
    found = re.split(r"\n(?=      - )", block.split("\n    steps:\n", 1)[1])
    return [step.rstrip("\n") for step in found]


def jobs():
    found = {}
    for block in workflow()[1].values():
        part = re.search(r"^      RECALL_TEST_PART: ([\w-]+)$", block, re.M)
        calls = re.findall(r"^        run: scripts/ci\.sh (\w+)$", block, re.M)
        groups = [call for call in calls if call in GROUPS]
        if groups:
            found[part[1] if part else "all"] = groups
    return found


def modules():
    def listed(part):
        environment = {**os.environ, "RECALL_TEST_PART": part}
        package = subprocess.run(
            ["swift", "package", "--disable-keychain", "dump-package"],
            cwd=ROOT,
            env=environment,
            check=True,
            capture_output=True,
        ).stdout
        return part, {each["name"] for each in json.loads(package)["targets"] if each["type"] == "test"}

    with concurrent.futures.ThreadPoolExecutor(3) as pool:
        return dict(pool.map(listed, ["app-and-audio", "others", "all"]))


def selection(part, group):
    with tempfile.TemporaryDirectory() as folder:
        swift, record = pathlib.Path(folder, "swift"), pathlib.Path(folder, "record")
        swift.write_text(FAKE_SWIFT)
        swift.chmod(0o755)
        environment = {
            "PATH": f"{folder}:/usr/bin:/bin",
            "RECORD": str(record),
            "RUNNER_TEMP": folder,
            "GITHUB_ACTIONS": "true",
            "RECALL_TEST_PART": part,
        }
        subprocess.run(
            ["/bin/bash", str(ROOT / "scripts/ci.sh"), group], env=environment, capture_output=True
        )
        calls = [json.loads(line) for line in record.read_text().splitlines()]
    if len(calls) != 1 or calls[0][0] != "test":
        raise AssertionError(f"{group} should start swift test once, not {calls}")
    options = calls[0]
    if ("--no-parallel" in options) != (group != "main"):
        raise AssertionError(f"only main may run tests side by side, not {group}: {options}")
    value = lambda name: re.compile(options[options.index(name) + 1]) if name in options else None
    return value("--filter"), value("--skip")


def runs(test, chosen):
    wanted, skipped = chosen
    return (wanted is None or bool(wanted.search(test))) and not (skipped and skipped.search(test))


def names():
    script = (ROOT / "scripts/ci.sh").read_text()
    listed = re.findall(r"^  ([A-Za-z]\w+)$", script, re.M)
    legacy = re.search(r"^legacy='(.+)'$", script, re.M)[1].split("|")
    return ["plainTest", "updateProcessHealthChanges", *listed, *legacy]


def listed(name):
    script = (ROOT / "scripts/ci.sh").read_text()
    return re.search(rf"^{name}=\(\n(.*?)\n\)$", script, re.M | re.S)[1].split()


def expected():
    script = (ROOT / "scripts/ci.sh").read_text()
    single = re.findall(r"^  expect_passed \w+ '(.+)' \"\$log\"$", script, re.M)
    suites = [f"Suite {suite} passed" for suite in listed("image_suites")]
    return single + [f"Test {case}() passed" for case in listed("serial_cases")] + suites


def group(part, name, lines, code=0):
    with tempfile.TemporaryDirectory() as folder:
        swift = pathlib.Path(folder, "swift")
        pathlib.Path(folder, "output").write_text("\n".join([*lines, "Test run with 9 tests passed", ""]))
        swift.write_text(f'#!/bin/sh\ncat "{folder}/output"\nexit {code}\n')
        swift.chmod(0o755)
        environment = {
            "PATH": f"{folder}:/usr/bin:/bin",
            "RUNNER_TEMP": folder,
            "GITHUB_ACTIONS": "true",
            "RECALL_TEST_PART": part,
        }
        done = subprocess.run(
            ["/bin/bash", "-x", str(ROOT / "scripts/ci.sh"), name],
            env=environment,
            capture_output=True,
            text=True,
        )
    looked = re.findall(r"^\++ grep -F '(.+)' \S+$", done.stderr, re.M)
    return done.returncode, looked


class Groups(unittest.TestCase):
    def test_every_possible_test_runs_in_a_job_that_builds_it(self):
        parts, built = jobs(), modules()
        self.assertEqual(sorted(parts), ["app-and-audio", "others"])
        self.assertEqual(built["app-and-audio"] | built["others"], built["all"])
        self.assertEqual(built["app-and-audio"] & built["others"], set())
        self.assertGreater(len(built["all"]), 5)
        self.assertGreater(len(names()), 20)
        missed = []
        for part, groups in {**parts, "all": sorted(GROUPS)}.items():
            chosen = [selection(part, group) for group in groups]
            for module in sorted(built[part]):
                for name in names():
                    for test in (f"{module}.{name}()", f"{module}.{name}/works()", f"{module}.Some/{name}()"):
                        if not any(runs(test, each) for each in chosen):
                            missed.append(f"{part}: {test}")
        self.assertEqual(missed, [])

    def test_each_named_test_is_looked_for_in_the_one_half_that_builds_it(self):
        wanted = expected()
        self.assertGreater(len(wanted), 30)
        found = {}
        for part in ("app-and-audio", "others", "all"):
            code, found[part] = group(part, "serial", wanted)
            self.assertEqual(code, 0, part)
        self.assertEqual(sorted(found["all"]), sorted(wanted))
        self.assertEqual(sorted(found["app-and-audio"] + found["others"]), sorted(wanted))
        for part in ("app-and-audio", "others"):
            missing = found[part][-1]
            self.assertNotEqual(group(part, "serial", [line for line in wanted if line != missing])[0], 0, missing)

    def test_every_name_the_script_looks_for_is_in_exactly_one_half(self):
        halves = {"app-and-audio": set(), "others": set()}
        for file in (ROOT / "Tests").rglob("*.swift"):
            module = file.relative_to(ROOT / "Tests").parts[0]
            half = "app-and-audio" if module in ("RecallAppTests", "RecallAudioTests") else "others"
            halves[half].update(re.findall(r"\b(?:func|struct|class|actor|enum) +(\w+)", file.read_text()))
        for line in expected():
            name = line.split()[1].split("(")[0]
            self.assertEqual(sum(name in half for half in halves.values()), 1, name)

    def test_a_failed_test_run_fails_every_group(self):
        script = (ROOT / "scripts/ci.sh").read_text()
        lines = expected() + re.findall(r"^  grep -F '(.+)' \"\$log\"$", script, re.M)
        for part, names in {**jobs(), "all": sorted(GROUPS)}.items():
            for name in names:
                self.assertEqual(group(part, name, lines)[0], 0, f"{part} {name}")
                self.assertNotEqual(group(part, name, lines, code=1)[0], 0, f"{part} {name}")

    def test_no_step_can_skip_or_hide_a_failure(self):
        head, blocks = workflow()
        self.assertEqual(
            set(re.findall(r"^([\w-]+):", head, re.M)), {"name", "on", "concurrency", "permissions"}
        )
        for job, block in blocks.items():
            if "ci.sh" not in block:
                continue
            settings = keys(block.split("\n    steps:\n", 1)[0], 4)
            package = settings.get("if") == PUSH
            if package:
                settings.pop("if")
            self.assertEqual(set(settings) - {"outputs"}, {"runs-on", "timeout-minutes", "env"}, job)
            self.assertEqual(package, job == "package", job)
            self.assertNotIn("continue-on-error", block, job)
            for step in steps(block):
                if "ci.sh" in step:
                    found = keys(step.replace("      - ", "        ", 1), 8)
                    condition = {} if package else {"if": IDLE}
                    self.assertRegex(found.pop("run", ""), r"^scripts/ci\.sh [a-z]+$", step)
                    self.assertEqual(
                        {name: found[name] for name in found if name not in ("name", "timeout-minutes")},
                        condition,
                        step,
                    )
            if not package:
                self.assertEqual([step for step in steps(block) if "id: tested" in step], [LOOKUP], job)

    def test_each_test_job_builds_after_the_restore_and_before_its_tests(self):
        blocks = workflow()[1]
        for job, wanted in ORDER.items():
            found = []
            for step in steps(blocks[job]):
                if "actions/cache" in step:
                    found.append("restore" if "actions/cache/restore@" in step else "other cache step")
                found += re.findall(r"^        run: scripts/ci\.sh (\w+)$", step, re.M)
            self.assertEqual(found, wanted, f"{job}: tests must run on a build of these files")

    def test_the_result_waits_for_every_job_and_checks_each(self):
        blocks = workflow()[1]
        result = blocks.pop("build-lint-test")
        settings = keys(result, 4)
        self.assertEqual(settings["if"], "always()")
        self.assertNotIn("continue-on-error", keys(result, 4))
        needed = re.fullmatch(r"\[(.+)\]", settings["needs"])[1].split(", ")
        self.assertEqual(sorted(needed), sorted(blocks))
        gate = steps(result)[0]
        self.assertEqual(set(keys(gate.replace("      - ", "        ", 1), 8)), {"name", "env", "run"})
        for job in blocks:
            name = re.search(rf"^          (\w+): \${{{{ needs\.{job}\.result }}}}$", gate, re.M)
            self.assertIsNotNone(name, job)
            wanted = '"$wanted"' if job == "package" else "success"
            self.assertIn(f'"${name[1]}" != {wanted}', gate, job)

    def test_the_result_is_green_only_when_everything_passed(self):
        gate = steps(workflow()[1]["build-lint-test"])[0]
        script = re.sub(r"^ {10}", "", gate.split("\n        run: |\n", 1)[1], flags=re.M)
        tree, other = "a" * 40, "b" * 40
        green = {
            ("pull_request", "success", "success", "skipped", tree, tree),
            ("push", "success", "success", "success", tree, tree),
        }
        results = ("success", "failure", "cancelled", "skipped")
        cases = list(itertools.product(("pull_request", "push"), results, results, results, [tree], [tree]))
        cases += [(*case[:4], *trees) for case in green for trees in ((tree, other), ("", ""), ("x", "x"))]

        def run(case):
            with tempfile.TemporaryDirectory() as folder:
                names = ("EVENT", "OTHERS", "APP_AND_AUDIO", "PACKAGE", "FIRST_TREE", "SECOND_TREE")
                environment = {
                    **dict(zip(names, case)),
                    "PATH": "/usr/bin:/bin",
                    "FIRST_REUSED": "",
                    "SECOND_REUSED": "",
                    "RUNS": "runs",
                    "GITHUB_STEP_SUMMARY": f"{folder}/summary",
                }
                done = subprocess.run(
                    ["/bin/bash", "-e", "-c", script], cwd=folder, env=environment, capture_output=True
                )
                return case, done.returncode == 0

        with concurrent.futures.ThreadPoolExecutor(4) as pool:
            self.assertEqual({case for case, passed in pool.map(run, cases) if passed}, green)


if __name__ == "__main__":
    unittest.main()
