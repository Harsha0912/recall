import concurrent.futures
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


if __name__ == "__main__":
    unittest.main()
