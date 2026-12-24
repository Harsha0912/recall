import json
from pathlib import Path
import runpy
import signal
import subprocess
import unittest
from unittest.mock import call, patch


RUN = runpy.run_path(str(Path(__file__).with_name("verify-update-trial.py")))["run"]
SUMMARY = "Test run with 1 test passed after 0.1 seconds."


def fixture(trigger, rollback):
    gap = 9 if rollback else 4
    return "UPDATE_TRIAL_V1 " + json.dumps({
        "trigger": trigger, "searchPassed": not rollback, "rolledBack": rollback,
        "previousStart": "2027-01-15T08:00:00Z", "protectedAt": "2027-01-16T07:59:59Z",
        "eligibleAt": "2027-01-16T08:00:00Z", "lastCapture": "2027-01-16T08:00:00Z",
        "gapSeconds": gap, "nextStart": f"2027-01-16T08:00:0{gap}Z",
        "installedVersion": "2", "installedRevision": "a" * 40,
        "candidateVersion": "3", "candidateRevision": "b" * 40,
        "nextVersion": "2" if rollback else "3", "nextRevision": ("a" if rollback else "b") * 40,
    })


ROWS = [fixture(mode, rollback) for mode in ("daily", "manual") for rollback in (False, True)]


class UpdateTrialTest(unittest.TestCase):
    def report(self, rows, summary=SUMMARY, code=0):
        with patch("subprocess.Popen") as launch:
            child = launch.return_value.__enter__.return_value
            child.communicate.return_value = ("\n".join(["private log", *rows, summary]), None)
            child.returncode = code
            report = RUN()
        command = launch.call_args.args[0]
        self.assertNotIn("--skip-build", command)
        self.assertIn("--skip-update", command)
        self.assertIn("--disable-automatic-resolution", command)
        self.assertEqual(command[-2:], ["--filter", "updateTrialReopensAfterEachAction"])
        self.assertEqual(launch.call_args.kwargs["env"]["RECALL_UPDATE_TRIAL"], "generated-v1")
        self.assertNotIn("private log", json.dumps(report))
        return report

    def test_requires_successful_selection(self):
        result = self.report(ROWS[::-1])
        self.assertEqual(result["status"], "pass")
        self.assertEqual([r["gapSeconds"] for r in result["scenarios"]], [4, 9, 4, 9])
        self.assertEqual(self.report(ROWS, code=1)["status"], "fail")
        self.assertEqual(self.report(ROWS, "Test run with 0 tests passed")["status"], "fail")

    def test_rejects_ambiguous_summaries(self):
        for summary in [
            "", "warning: No matching test cases were run\n" + SUMMARY,
            "Test run with 2 tests passed after 0.1 seconds.",
            "Test run with 1 test failed, 0 passed after 0.1 seconds.",
            "Test run with 1 test passed after many seconds.",
            SUMMARY + " failed", SUMMARY + "\n" + SUMMARY,
        ]:
            with self.subTest(summary=summary):
                self.assertEqual(self.report(ROWS, summary)["status"], "fail")

    def test_timeout_stops_only_the_spawned_group(self):
        timeout = subprocess.TimeoutExpired("swift", 1800)
        for cleanup in [(None, None), timeout]:
            with patch("subprocess.Popen") as launch, patch("os.killpg") as stop:
                child = launch.return_value.__enter__.return_value
                child.communicate.side_effect = [timeout, cleanup]
                self.assertEqual(RUN()["failure"], "timeout")
                self.assertTrue(launch.call_args.kwargs["start_new_session"])
                expected = [call(child.pid, signal.SIGTERM)]
                if cleanup is timeout:
                    expected.append(call(child.pid, signal.SIGKILL))
                self.assertEqual(stop.call_args_list, expected)

    def test_control_c_stops_the_spawned_group(self):
        for cleanup in [(None, None), subprocess.TimeoutExpired("swift", 10), KeyboardInterrupt]:
            with patch("subprocess.Popen") as launch, patch("os.killpg") as stop:
                launch.return_value.__exit__.return_value = False
                child = launch.return_value.__enter__.return_value
                child.communicate.side_effect = [KeyboardInterrupt, cleanup]
                with self.assertRaises(KeyboardInterrupt):
                    RUN()
                expected = [call(child.pid, signal.SIGTERM)]
                if cleanup != (None, None):
                    expected.append(call(child.pid, signal.SIGKILL))
                self.assertEqual(stop.call_args_list, expected)

    def test_rejects_bad_evidence(self):
        for rows in [
            [], ROWS[:-1], ROWS + ROWS[:1], ROWS + ["UPDATE_TRIAL_V1 {"],
            ROWS[:3] + [ROWS[3].replace("{", '{"rolledBack":true,')],
            ROWS[:3] + [ROWS[3].replace("a" * 40, "b" * 40)],
            ROWS[:3] + [ROWS[3].replace('"gapSeconds": 9', '"gapSeconds": 4')],
            ROWS[:3] + [ROWS[3].replace("false", "0")],
        ]:
            with self.subTest(rows=rows):
                self.assertEqual(self.report(rows)["status"], "fail")


if __name__ == "__main__":
    unittest.main()
