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
LONG = "same start " * 500


def target(name, *needs, kind="regular", path=None):
    described = {
        "name": name,
        "type": kind,
        "dependencies": [{"byName": [need, None]} for need in needs]
        + [{"product": ["Library", "library", None, None]}],
    }
    if path:
        described["path"] = path
    return described


PACKAGE = {
    "targets": [
        target("Core"),
        target("Screen", "Core"),
        target("Kit", "Screen"),
        target("App", "Kit"),
        target("Other"),
        target("Helper", "Other", path="Tests/Helper"),
        target("AppTests", "App", kind="test"),
        target("OtherTests", "Helper", kind="test"),
    ]
}
FILES = [
    "Sources/Core/core.swift",
    "Sources/Screen/screen.swift",
    "Sources/Kit/kit.swift",
    "Sources/App/main.swift",
    "Sources/App/Page/index.html",
    "Sources/Other/other.swift",
    "Tests/Helper/helper.swift",
    "Tests/AppTests/tests.swift",
    "Tests/OtherTests/tests.swift",
    "Package.swift",
    "Package.resolved",
]


class Times(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = pathlib.Path(folder.name) / "repo"
        self.tools = pathlib.Path(folder.name) / "tools"
        self.tools.mkdir()
        self.describe(PACKAGE)
        for name in FILES:
            self.write(name, LONG + "one")
        (self.root / ".build").mkdir()
        self.git("init", "-q")
        self.git("add", *FILES)
        self.stamp(OLD)
        self.assertEqual(self.run_script("save").returncode, 0)
        self.stamp(NEW)

    def write(self, name, text):
        file = self.root / name
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(text)
        os.utime(file, ns=(NEW, NEW))

    def describe(self, package, code=0):
        (self.tools / "package.json").write_text(
            package if isinstance(package, str) else json.dumps(package)
        )
        tool = self.tools / "swift"
        tool.write_text(
            '#!/bin/sh\n[ "$*" = "package dump-package" ] || exit 9\n'
            '[ -z "$RECALL_TEST_PART" ] || exit 8\n'
            f'cat "{self.tools}/package.json"\nexit {code}\n'
        )
        tool.chmod(0o755)

    def git(self, *words):
        subprocess.run(["git", *words], cwd=self.root, check=True)

    def run_script(self, *words):
        return subprocess.run(
            [sys.executable, "-IB", str(SCRIPT), *words],
            cwd=self.root,
            capture_output=True,
            text=True,
            env={**os.environ, "PATH": f"{self.tools}:{os.environ['PATH']}", "RECALL_TEST_PART": "x"},
        )

    def stamp(self, time):
        for name in FILES:
            os.utime(self.root / name, ns=(time, time))

    def assert_kept(self, *kept):
        done = self.run_script("restore")
        self.assertEqual(done.returncode, 0, done.stderr)
        found = {
            name
            for name in FILES
            if (self.root / name).exists() and (self.root / name).stat().st_mtime_ns != NEW
        }
        self.assertEqual(found, set(kept))
        for name in kept:
            self.assertEqual((self.root / name).stat().st_mtime_ns, OLD)

    def test_nothing_changed_keeps_every_exact_time(self):
        self.assert_kept(*FILES)

    def test_a_change_late_in_a_file_reaches_everything_that_depends_on_it(self):
        self.write("Sources/Screen/screen.swift", LONG + "two")
        self.assert_kept(
            "Sources/Core/core.swift",
            "Sources/Other/other.swift",
            "Tests/Helper/helper.swift",
            "Tests/OtherTests/tests.swift",
            "Package.swift",
            "Package.resolved",
        )

    def test_the_app_build_after_a_recorded_test_build_still_sees_what_changed(self):
        self.write("Sources/Screen/screen.swift", LONG + "two")
        kept = (
            "Sources/Core/core.swift",
            "Sources/Other/other.swift",
            "Tests/Helper/helper.swift",
            "Tests/OtherTests/tests.swift",
            "Package.swift",
            "Package.resolved",
        )
        self.assert_kept(*kept)
        self.assertEqual(self.run_script("save").returncode, 0)
        self.assert_kept(*kept)

    def test_a_page_change_reaches_its_module_and_tests_only(self):
        self.write("Sources/App/Page/index.html", LONG + "two")
        self.assert_kept(
            *(name for name in FILES if not name.startswith(("Sources/App/", "Tests/AppTests/")))
        )

    def test_a_test_change_reaches_only_those_tests(self):
        self.write("Tests/AppTests/tests.swift", LONG + "two")
        self.assert_kept(*(name for name in FILES if name != "Tests/AppTests/tests.swift"))

    def test_a_module_with_its_own_path_is_followed(self):
        self.write("Tests/Helper/helper.swift", LONG + "two")
        self.assert_kept(
            *(name for name in FILES if not name.startswith(("Tests/Helper/", "Tests/OtherTests/")))
        )

    def test_added_deleted_and_renamed_files_count_as_changes(self):
        core = "Sources/Core/core.swift"
        rest = [name for name in FILES if "Other" in name or "Helper" in name] + FILES[-2:]
        with self.subTest("added"):
            self.write("Sources/Core/added.swift", "one")
            self.git("add", "Sources")
            self.assert_kept(*rest)
        with self.subTest("renamed"):
            self.stamp(NEW)
            self.git("rm", "-q", "--cached", "Sources/Core/added.swift")
            (self.root / core).rename(self.root / "Sources/Core/moved.swift")
            self.git("add", "-A", "Sources/Core/moved.swift")
            self.git("rm", "-q", "--cached", core)
            FILES_LEFT = [name for name in rest if name != core]
            self.assert_kept(*FILES_LEFT)

    def test_a_deleted_file_counts_as_a_change(self):
        (self.root / "Sources/Screen/screen.swift").unlink()
        self.assert_kept(
            "Sources/Core/core.swift",
            *(name for name in FILES if "Other" in name or "Helper" in name),
            *FILES[-2:],
        )

    def test_a_changed_manifest_or_pin_keeps_nothing(self):
        for name in FILES[-2:]:
            with self.subTest(name):
                self.stamp(NEW)
                self.write(name, LONG + "two")
                self.assert_kept()
                self.write(name, LONG + "one")

    def test_a_changed_file_outside_every_module_keeps_nothing(self):
        self.write("Sources/Unknown/file.swift", "one")
        self.git("add", "Sources")
        self.assert_kept()

    def test_a_link_is_left_alone(self):
        link = self.root / "Sources/Other/link.swift"
        link.symlink_to(self.root / "outside.swift")
        self.write("outside.swift", "one")
        self.git("add", "Sources")
        self.run_script("save")
        self.assertNotIn("link.swift", (self.root / ".build/source-times.json").read_text())

    def test_an_unreadable_package_keeps_nothing(self):
        for package, code in [("{", 0), ("[]", 0), ('{"targets": [{}]}', 0), (PACKAGE, 1)]:
            with self.subTest(package=str(package)[:20], code=code):
                self.stamp(NEW)
                self.describe(package, code)
                self.assert_kept()

    def test_a_missing_or_damaged_record_keeps_nothing(self):
        record = self.root / ".build/source-times.json"
        good = json.loads(record.read_text())
        name = FILES[0]
        damaged = [None, "{", "[]", "[" * 100_000]
        damaged += [json.dumps({**good, name: entry}) for entry in ("one", ["one", "two"], ["one"])]
        damaged += [json.dumps({**good, name: [good[name][0], time]}) for time in (-1, 10**40, True)]
        for text in damaged:
            with self.subTest(text=str(text)[-40:]):
                self.stamp(NEW)
                record.unlink(missing_ok=True)
                if text is not None:
                    record.write_text(text)
                self.assert_kept()

    def test_an_unknown_word_fails(self):
        self.assertNotEqual(self.run_script("other").returncode, 0)


if __name__ == "__main__":
    unittest.main()
