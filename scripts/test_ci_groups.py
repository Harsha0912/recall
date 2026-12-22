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


def jobs():
    text = (ROOT / ".github/workflows/ci.yml").read_text()
    found = {}
    for block in re.split(r"\n(?=  [\w-]+:\n)", text.split("\njobs:\n", 1)[1]):
        part = re.search(r"^      RECALL_TEST_PART: ([\w-]+)$", block, re.M)
        calls = re.findall(r"^        run: scripts/ci\.sh (.+)$", block, re.M)
        groups = [word for call in calls for word in call.split() if word in GROUPS]
        if groups:
            found[part[1] if part else "all"] = groups
    return found


def modules():
    text = (ROOT / "Package.swift").read_text()
    names = set(re.findall(r'\.testTarget\(\s*name: "(\w+)"', text))
    first = set(re.findall(r'"(\w+)"', re.search(r"let appAndAudioTests: Set = \[(.*?)\]", text)[1]))
    return {"app-and-audio": first, "others": names - first, "all": names}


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
        self.assertEqual(set().union(*(built[part] for part in parts)), built["all"])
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


if __name__ == "__main__":
    unittest.main()
