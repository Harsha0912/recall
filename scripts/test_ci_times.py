import json
import os
import pathlib
import subprocess
import sys
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parent / "ci_times.py"
OLD = 1_700_000_000_123_456_789
NEW = 1_800_000_000_987_654_321


class Times(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = pathlib.Path(folder.name)
        self.source = self.root / "Sources/App/main.swift"
        self.page = self.root / "Sources/App/Page/index.html"
        self.resolved = self.root / "Package.resolved"
        for file in (self.source, self.page, self.resolved):
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_text("one")
            os.utime(file, ns=(OLD, OLD))
        (self.root / ".build").mkdir()
        subprocess.run(["git", "init", "-q"], cwd=self.root, check=True)
        subprocess.run(["git", "add", "Sources", "Package.resolved"], cwd=self.root, check=True)

    def run_script(self, *words):
        return subprocess.run(
            [sys.executable, "-IB", str(SCRIPT), *words],
            cwd=self.root,
            capture_output=True,
            text=True,
        )

    def check_out_again(self):
        for file in (self.source, self.page, self.resolved):
            os.utime(file, ns=(NEW, NEW))

    def time(self, file):
        return file.stat().st_mtime_ns

    def test_unchanged_files_get_their_exact_times_back(self):
        self.assertEqual(self.run_script("save").returncode, 0)
        self.check_out_again()
        self.assertEqual(self.run_script("restore").returncode, 0)
        for file in (self.source, self.page, self.resolved):
            self.assertEqual(self.time(file), OLD)

    def test_a_changed_file_of_the_same_size_keeps_its_new_time(self):
        for changed in (self.source, self.page, self.resolved):
            with self.subTest(changed=changed.name):
                changed.write_text("one")
                os.utime(changed, ns=(OLD, OLD))
                self.run_script("save")
                changed.write_text("two")
                self.check_out_again()
                self.run_script("restore")
                self.assertEqual(self.time(changed), NEW)
                changed.write_text("one")

    def test_a_new_file_keeps_its_new_time(self):
        self.run_script("save")
        added = self.root / "Sources/App/added.swift"
        added.write_text("one")
        os.utime(added, ns=(NEW, NEW))
        subprocess.run(["git", "add", "Sources"], cwd=self.root, check=True)
        self.run_script("restore")
        self.assertEqual(self.time(added), NEW)

    def test_a_missing_or_damaged_record_changes_nothing(self):
        record = self.root / ".build/source-times.json"
        name = "Sources/App/main.swift"
        damaged = [None, "{", "[]", json.dumps({name: "one"}), json.dumps({name: ["one", "two"]})]
        for text in damaged:
            with self.subTest(text=text):
                record.unlink(missing_ok=True)
                if text is not None:
                    record.write_text(text)
                self.check_out_again()
                self.assertEqual(self.run_script("restore").returncode, 0)
                self.assertEqual(self.time(self.source), NEW)

    def test_an_unknown_word_fails(self):
        self.assertNotEqual(self.run_script("other").returncode, 0)


if __name__ == "__main__":
    unittest.main()
