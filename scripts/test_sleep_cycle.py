import json
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parent.parent
EMPTY = "moments 0, frames 0, audio clips 0"
ACTIVE = "moments 2, frames 3, audio clips 1"
SCREEN = "moments 1, frames 0, audio clips 0"

STUBS = """
set -eu
source "$1"
shift
report() { echo "$*"; }
cycle_root() { echo "$TMPDIR"; }
jobs() {
    [[ "$1" == -pr ]] || exit 2
    if [[ "$running" == yes ]]; then echo "$CHILD"; fi
}
field() {
    [[ "$1" == pid ]] || exit 2
    echo "$STATUS"
}
recall=fake_recall
fake_recall() {
    if [[ "$1" == status ]]; then
        echo "private-marker" >&2
        echo "private-marker"
        echo "$CLI_OUTPUT"
        return "$CLI_EXIT"
    fi
    if [[ "$1" == config ]]; then
        [[ "$2" == show ]] || return 1
        echo "private-marker" >&2
        if [[ "$CORRUPT" == yes ]]; then echo "{}" > "$RECALL_DATA_DIR/config.json"; fi
        return "$CLI_EXIT"
    fi
    if [[ "$1" != debug ]]; then
        echo "$1" >> events
        if [[ "$1" == quit && "$STUCK" == no ]]; then running=no; fi
        return 0
    fi
    [[ "$2" == rows && "$3" == --from && "$5" == --to ]] || return 1
    case "$4/$6" in
        a/b) echo "$BEFORE" ;;
        c/d) echo "$LOCKED" ;;
        e/f) echo "$AFTER" ;;
        *) return 1 ;;
    esac
    [[ "$4" != "$FAIL_QUERY" ]]
}
kill() {
    [[ "$2" == 123 ]] || exit 2
    case "$1" in
        -0) [[ "$running" == yes ]] ;;
        -TERM) echo "term $2" >> events ;;
        *) exit 2 ;;
    esac
}
sleep() { echo "sleep $1" >> events; STATUS="$AFTER_STATUS"; CHILD="$AFTER_CHILD"; }
wait() { echo "wait $1" >> events; }
"""


class SleepCycleTests(unittest.TestCase):
    def setUp(self):
        sandbox = tempfile.TemporaryDirectory(dir=ROOT)
        self.addCleanup(sandbox.cleanup)
        self.home = Path(sandbox.name)
        self.temp = self.home / "temporary"
        self.temp.mkdir()
        self.data = self.home / "data"
        self.data.mkdir()
        self.db = self.data / "recall.db"
        self.db.write_bytes(b"fixture")

    def run_helper(self, command, *args, **changes):
        env = dict(HOME=str(self.home), TMPDIR=str(self.temp), PATH="/bin",
                   CLI_EXIT="0", CLI_OUTPUT="", CORRUPT="no",
                   CHILD="123", STATUS="123", AFTER_STATUS="123", AFTER_CHILD="123",
                   RECALL_DATA_DIR=str(self.data), BEFORE=ACTIVE, LOCKED=EMPTY,
                   AFTER=ACTIVE, FAIL_QUERY="", STUCK="no")
        env.update(changes)
        return subprocess.run(
            ["/bin/bash", "-c", STUBS + command, "fixture",
             ROOT / "scripts/lib/sleep-cycle.sh", *args],
            env=env, cwd=self.home, capture_output=True, text=True, timeout=5,
        )

    def test_new_directory_only(self):
        target = self.temp / "recall-cycle-new"
        cmd = 'fresh_cycle_directory "$1"'
        self.assertEqual(self.run_helper(cmd, target).returncode, 0)
        self.assertEqual(target.stat().st_mode & 0o777, 0o700)
        legacy = self.home / "Recall"
        storage = self.home / "storage"
        storage.mkdir()
        legacy.symlink_to(storage)
        alias = self.temp / "recall-cycle-alias"
        alias.symlink_to(legacy)
        support = self.home / "Library/Application Support"
        support.mkdir(parents=True)
        for path in [target, self.data, legacy / "child", alias / "child",
                     storage / "recall-cycle-hidden", self.temp / "wrong-prefix",
                     self.temp / "../recall-cycle-escaped",
                     support / "Recall", self.home / "missing/child", alias]:
            with self.subTest(path=path):
                self.assertNotEqual(self.run_helper(cmd, path).returncode, 0)
        self.assertFalse((legacy / "child").exists())
        self.assertFalse((support / "Recall").exists())
        self.assertFalse((self.home / "missing").exists())

        self.assertFalse((storage / "recall-cycle-hidden").exists())
        self.assertFalse((self.home / "recall-cycle-escaped").exists())
        result = self.run_helper(cmd, alias / "recall-cycle-test", TMPDIR=str(alias))
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((storage / "recall-cycle-test").exists())

    def test_isolated_settings(self):
        self.assertEqual(self.run_helper("write_cycle_settings").returncode, 0)
        settings = json.loads((self.data / "config.json").read_text())
        self.assertEqual(settings["hotKeys"], dict(pause="", callMode="", search="", context=""))
        self.assertEqual(settings["server"], dict(enabled=False, port=3949))

    def test_settings_must_survive_validation(self):
        for change in [dict(CLI_EXIT="1"), dict(CORRUPT="yes")]:
            result = self.run_helper("write_cycle_settings", **change)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(result.stdout + result.stderr, "")
            (self.data / "config.json").unlink()

    def test_status_requires_success_and_keeps_output_private(self):
        match = "  Last transition: display-wake (simulated): handled at 10:00"
        for output, code, verdict in [(match, "0", "PASS"), (match, "1", "FAIL"),
                                      ("unrelated", "0", "FAIL")]:
            result = self.run_helper("check_cycle_status", CLI_OUTPUT=output, CLI_EXIT=code)
            self.assertEqual(result.stdout.strip(), verdict + " recall status shows the last transition")
            self.assertEqual(result.stderr, "")
        result = self.run_helper("expect start pid 123", STATUS="private-marker")
        self.assertEqual(result.stdout.strip(), "FAIL start: pid")
        self.assertEqual(result.stderr, "")

    def test_child_job_membership(self):
        result = self.run_helper("""
unset -f jobs wait
/bin/sleep 0.2 &
child=$!
cycle_child_running "$child"
if cycle_child_running "$$"; then exit 2; fi
wait "$child"
if cycle_child_running "$child"; then exit 3; fi
""")
        self.assertEqual(result.returncode, 0, result.stderr)

    def check_rows(self, **changes):
        return self.run_helper("check_lock_interval a b c d e f", **changes)

    def test_controls(self):
        full = self.check_rows()
        self.assertEqual(full.returncode, 0, full.stderr)
        self.assertEqual(full.stdout.count("PASS"), 3)
        partial = self.check_rows(AFTER=SCREEN)
        self.assertEqual(partial.returncode, 0)
        self.assertEqual(partial.stdout.count("SKIP"), 2)
        for change in [dict(BEFORE=EMPTY), dict(AFTER=EMPTY), dict(LOCKED=SCREEN),
                       dict(LOCKED=EMPTY.replace("frames 0", "frames 1")),
                       dict(LOCKED=EMPTY.replace("clips 0", "clips 1")),
                       dict(BEFORE="malformed"), dict(FAIL_QUERY="c"),
                       dict(FAIL_QUERY="a"), dict(FAIL_QUERY="e")]:
            with self.subTest(change=change):
                result = self.check_rows(**change)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("FAIL", result.stdout)

    def test_overlapping_control(self):
        result = self.run_helper("check_lock_interval a b c d c f")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("overlapping", result.stdout)

    def test_missing_or_empty_storage(self):
        self.db.unlink()
        self.assertNotEqual(self.check_rows().returncode, 0)
        self.db.touch()
        self.assertNotEqual(self.check_rows().returncode, 0)

    def test_shutdown_requires_child_and_matching_status(self):
        cmd = "app_pid=123; running=yes; stop_app"
        for change, expected in [
            (dict(CHILD="1234"), []),
            (dict(STATUS="456"), ["term 123"]),
            (dict(STATUS=""), ["term 123"]),
            (dict(AFTER_STATUS="456"), ["pause", "sleep 2", "term 123"]),
            (dict(AFTER_CHILD="456"), ["pause", "sleep 2"]),
        ]:
            with self.subTest(change=change):
                result = self.run_helper(cmd, **change)
                self.assertIn("FAIL", result.stdout)
                events = self.home / "events"
                self.assertEqual(events.read_text().splitlines() if events.exists() else [], expected)
                events.unlink(missing_ok=True)

    def test_scoped_shutdown(self):
        cmd = "app_pid=123; running=yes; stop_app; stop_app"
        for stuck, last in [("no", "wait 123"), ("yes", "term 123")]:
            events = self.home / "events"
            result = self.run_helper(cmd, STUCK=stuck)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(events.read_text().splitlines(), ["pause", "sleep 2", "quit", last])
            self.assertEqual("FAIL" in result.stdout, stuck == "yes")
            events.unlink()


if __name__ == "__main__":
    unittest.main()
