import json
from pathlib import Path
import runpy
import subprocess
import unittest
from unittest.mock import patch


RUN = runpy.run_path(str(Path(__file__).with_name("verify-workday.py")))["run"]
COUNTS = {
    "queries": 4,
    "search_correct": 4,
    "mcp_correct": 4,
    "missing_events": 0,
    "excluded_hits": 0,
    "storage_and_exclusion": 1,
    "cpu_us": 120,
    "elapsed_us": 200,
}


def row(**changes):
    return "WORKDAY_V1 " + json.dumps(dict(COUNTS, **changes))


class WorkdayTest(unittest.TestCase):
    def run_stub(self, output, exit_code=0):
        child = subprocess.CompletedProcess([], exit_code, "hidden build log\n" + output)
        with patch("subprocess.check_output", side_effect=["a" * 40, "hidden path"]), patch(
            "subprocess.run", return_value=child
        ) as launch:
            report = RUN()
        self.assertEqual(launch.call_args.args[0][-2:], ["--filter", "syntheticWorkday"])
        self.assertGreater(launch.call_args.kwargs["timeout"], 0)
        self.assertNotIn("hidden", json.dumps(report))
        return report

    def test_offline_pass_lists_unmeasured_items(self):
        report = self.run_stub(row())
        self.assertEqual(report["status"], "pass")
        self.assertTrue(report["dirty"])
        self.assertEqual(report["offline"], COUNTS)
        self.assertIn("test_process_peak_rss", report["skipped"])
        self.assertIn("live_capture", report["skipped"])
        self.assertIn("asr", report["skipped"])
        measured = self.run_stub(row(test_process_peak_rss_bytes=123))
        self.assertNotIn("test_process_peak_rss", measured["skipped"])

    def test_missing_duplicate_or_corrupt_report_fails(self):
        for output in [
            "", "Test skipped", row() + "\n" + row(), "WORKDAY_V1 {", "WORKDAY_V1 []",
            "WORKDAY_V1 {}", row(path="hidden"), row(cpu_us=True), row(cpu_us=-1),
        ]:
            with self.subTest(output=output):
                self.assertEqual(self.run_stub(output)["status"], "fail")

    def test_exit_and_counts_must_agree(self):
        self.assertEqual(self.run_stub(row(), 1)["status"], "fail")
        for output in [
            row(excluded_hits=1), row(storage_and_exclusion=0), row(missing_events=1),
            row(search_correct=3), row(mcp_correct=3),
            row(queries=3, search_correct=3, mcp_correct=3),
        ]:
            with self.subTest(output=output):
                self.assertEqual(self.run_stub(output)["status"], "fail")

    def test_timeout_fails_without_child_output(self):
        timeout = subprocess.TimeoutExpired("hidden command", 1800, output="hidden log")
        with patch("subprocess.check_output", side_effect=["a" * 40, ""]), patch(
            "subprocess.run", side_effect=timeout
        ):
            report = RUN()
        self.assertEqual(report["status"], "fail")
        self.assertEqual(report["failure"], "timeout")
        self.assertNotIn("hidden", json.dumps(report))


if __name__ == "__main__":
    unittest.main()
