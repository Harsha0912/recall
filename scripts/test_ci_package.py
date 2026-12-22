import concurrent.futures
import itertools
import pathlib
import re
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
HEAD = """name: CI

on:
  push:
    branches: [main]
  pull_request:

concurrency:
  group: ci-${{ github.event_name == 'pull_request' && github.ref || 'main' }}
  cancel-in-progress: ${{ github.event_name == 'pull_request' }}

permissions:
  contents: read
"""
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


def work(block):
    found = []
    for step in steps(block):
        for name in re.findall(r"^(?:      - |        )uses: (\S*cache\S*)@", step, re.M):
            found.append(name)
        found += re.findall(r"^        run: scripts/ci\.sh (\w+)$", step, re.M)
    return found


class Package(unittest.TestCase):
    def test_nothing_changes_every_job_at_once(self):
        self.assertEqual(workflow()[0], HEAD)
        saver = (ROOT / ".github/workflows/build-folder.yml").read_text()
        self.assertEqual(set(keys(saver, 0)), {"name", "on", "concurrency", "permissions", "jobs"})

    def test_no_job_can_skip_or_hide_a_failure(self):
        blocks = workflow()[1]
        self.assertEqual(sorted(blocks), ["build-lint-test", "main-and-app", "package", "quick-and-serial"])
        for job, block in blocks.items():
            if job == "build-lint-test":
                continue
            settings = keys(block.split("\n    steps:\n", 1)[0], 4)
            self.assertEqual(set(settings), {"runs-on", "timeout-minutes", "outputs"}, job)
            self.assertNotIn("continue-on-error", block, job)
            self.assertEqual([step for step in steps(block) if "id: tested" in step], [LOOKUP], job)
            for step in steps(block):
                if "ci.sh" in step:
                    found = keys(step.replace("      - ", "        ", 1), 8)
                    self.assertEqual(set(found), {"name", "if", "timeout-minutes", "run"}, step)
                    self.assertEqual(found["if"], "steps.tested.outputs.run == ''", step)
                    self.assertRegex(found["run"], r"^scripts/ci\.sh [a-z]+$", step)
        restore = "actions/cache/restore"
        self.assertEqual(
            [work(blocks[job]) for job in sorted(blocks)[1:]],
            [
                [restore, "build", "main", "app", "mcp"],
                [restore, "package"],
                ["quick", restore, "build", "serial", "legacy"],
            ],
        )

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
            self.assertIn(f'"${name[1]}" != success', gate, job)
        for output in ("tree", "reused"):
            used = re.findall(rf"needs\.([\w-]+)\.outputs\.{output} }}}}$", gate, re.M)
            self.assertEqual(sorted(used), sorted(blocks), output)

    def test_the_result_is_green_only_when_everything_passed(self):
        gate = steps(workflow()[1]["build-lint-test"])[0]
        script = re.sub(r"^ {10}", "", gate.split("\n        run: |\n", 1)[1], flags=re.M)
        tree, other = "a" * 40, "b" * 40
        green = ("success", "success", "success", tree, tree, tree)
        results = ("success", "failure", "cancelled", "skipped", "")
        cases = [(*each, tree, tree, tree) for each in itertools.product(results, repeat=3)]
        mixed = ((tree, tree, other), (tree, other, tree), (other, tree, tree), (tree, tree, ""))
        cases += [(*green[:3], *trees) for trees in (*mixed, ("", "", ""), ("x", "x", "x"))]

        def run(case):
            with tempfile.TemporaryDirectory() as folder:
                names = ("MAIN_AND_APP", "QUICK_AND_SERIAL", "PACKAGE", "FIRST_TREE", "SECOND_TREE", "THIRD_TREE")
                environment = {
                    **dict(zip(names, case)),
                    "PATH": "/usr/bin:/bin",
                    "FIRST_REUSED": "",
                    "SECOND_REUSED": "",
                    "THIRD_REUSED": "",
                    "RUNS": "runs",
                    "GITHUB_STEP_SUMMARY": f"{folder}/summary",
                }
                done = subprocess.run(
                    ["/bin/bash", "-e", "-c", script], cwd=folder, env=environment, capture_output=True
                )
                return case, done.returncode == 0

        with concurrent.futures.ThreadPoolExecutor(4) as pool:
            self.assertEqual({case for case, passed in pool.map(run, cases) if passed}, {green})

    def test_the_package_part_builds_the_app_and_then_tests_that_app(self):
        def package(**codes):
            with tempfile.TemporaryDirectory() as folder:
                scripts, record = pathlib.Path(folder, "scripts"), pathlib.Path(folder, "record")
                scripts.mkdir()
                (scripts / "ci.sh").write_text((ROOT / "scripts/ci.sh").read_text())
                app = scripts / "build-app.sh"
                app.write_text(
                    f'#!/bin/bash\necho "app $RECALL_SIGN_IDENTITY" >> "{record}"\nexit {codes.get("app", 0)}\n'
                )
                app.chmod(0o755)
                for name in ("ci_times", "test_mcp_stdio"):
                    (scripts / f"{name}.py").write_text(
                        f"import sys\nopen({str(record)!r}, 'a').write(' '.join(['{name}', *sys.argv[1:]]) + '\\n')\n"
                        f"sys.exit({codes.get(name, 0)})\n"
                    )
                environment = {"PATH": "/usr/bin:/bin", "RUNNER_TEMP": folder, "GITHUB_ACTIONS": "true"}
                done = subprocess.run(
                    ["/bin/bash", str(scripts / "ci.sh"), "package"], env=environment, capture_output=True
                )
                return done.returncode == 0, record.read_text().splitlines()

        steps = ["ci_times restore", "app -", "test_mcp_stdio build/Recall.app/Contents/MacOS/recall"]
        self.assertEqual(package(), (True, steps))
        self.assertEqual(package(ci_times=1), (False, steps[:1]))
        self.assertEqual(package(app=1), (False, steps[:2]))
        self.assertEqual(package(test_mcp_stdio=1), (False, steps))

    def test_only_main_saves_a_build_folder_and_every_job_can_restore_it(self):
        checks = (ROOT / ".github/workflows/ci.yml").read_text()
        saver = (ROOT / ".github/workflows/build-folder.yml").read_text()
        self.assertNotIn("actions/cache/save", checks)
        self.assertEqual(saver.count("actions/cache/save@"), 1)
        self.assertIn("\non:\n  push:\n    branches: [main]\n\n", saver)
        order = []
        for step in steps(saver.split("\njobs:\n", 1)[1]):
            found = keys(step.replace("      - ", "        ", 1), 8)
            self.assertLessEqual(set(found), {"name", "uses", "with", "run"}, step)
            order.append(found.get("run") or found["uses"].split("@")[0])
        self.assertEqual(
            order,
            [
                "actions/checkout",
                "actions/cache/restore",
                "scripts/ci.sh build",
                "scripts/ci.sh package",
                "actions/cache/save",
            ],
        )
        self.assertNotIn("continue-on-error", saver)
        found = re.findall(r"^          key: (.+)$", checks + saver, re.M)
        self.assertEqual((len(found), len(set(found))), (5, 1))


if __name__ == "__main__":
    unittest.main()
