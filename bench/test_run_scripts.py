import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


BENCH = Path(__file__).resolve().parent
TOOLS = ("ffmpeg", "whisper-cli", "whisper-server", "whisperkit-cli", "swift", "curl")
HALVES = {
    "run_asr.sh": ("engines", "asr", "whole/ami_10min/", "whispercpp-base.en"),
    "run_diarization.sh": ("diarizers", "diarization", "", "fluidaudio-offline"),
}


class RunScriptsTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.bench = Path(temp.name).resolve() / "bench"
        self.tools = self.bench.parent / "tools"
        self.calls = self.bench.parent / "calls"
        self.tools.mkdir()
        for name in TOOLS:
            self.executable(self.tools / name, "exit 1")
        self.executable(self.tools / "uv", f'printf "%s\\n" "$*" >> "{self.calls}"')
        for script, (folder, *_) in HALVES.items():
            (self.bench / folder).mkdir(parents=True)
            shutil.copy(BENCH / script, self.bench / script)
            for runner in (BENCH / folder).glob("*.sh"):
                self.executable(self.bench / folder / runner.name, "exit 1")

    def executable(self, path, body):
        path.write_text(f"#!/bin/sh\n{body}\n")
        path.chmod(0o755)

    def run_with_failing_warm_ups(self, script, *options):
        folder = HALVES[script][1]
        old = self.bench / "results" / folder / "old" / "meta.json"
        old.parent.mkdir(parents=True, exist_ok=True)
        old.write_text("{}")
        result = subprocess.run(
            ["/bin/bash", str(self.bench / script), *options],
            env={"PATH": f"{self.tools}:/usr/bin:/bin", "HOME": os.fspath(self.bench.parent)},
            stdin=subprocess.DEVNULL, capture_output=True, text=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("failed during warm-up", result.stderr)
        return old, self.calls.read_text().splitlines()[-1]

    def test_chosen_engines_leave_the_full_results_alone(self):
        for script, (_, folder, whole, engine) in HALVES.items():
            with self.subTest(script=script):
                old, summary = self.run_with_failing_warm_ups(script, "--engines", engine)
                self.assertTrue(old.exists())
                partial = self.bench / "results" / "partial" / folder
                self.assertTrue((partial / (whole + engine) / "meta.json").exists())
                self.assertIn(f" {partial} ", summary)
                self.assertTrue(summary.endswith("--mode partial"), summary)

    def test_a_full_run_keeps_a_row_for_an_engine_that_fails_its_warm_up(self):
        for script, (_, folder, whole, _) in HALVES.items():
            with self.subTest(script=script):
                old, summary = self.run_with_failing_warm_ups(script)
                self.assertFalse(old.exists())
                listed = subprocess.run(
                    ["/bin/bash", str(self.bench / script), "--list"],
                    capture_output=True, text=True, check=True,
                ).stdout.split()
                rows = (self.bench / "results" / folder / whole).glob("*/meta.json")
                self.assertEqual(sorted(path.parent.name for path in rows), sorted(listed))
                self.assertTrue(summary.endswith("--mode full"), summary)


if __name__ == "__main__":
    unittest.main()
