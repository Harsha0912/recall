from io import BytesIO
import json
import os
import signal
from pathlib import Path
import runpy
import subprocess
import unittest
from unittest.mock import patch


RUN = runpy.run_path(str(Path(__file__).with_name("verify-workday.py")))["run"]
INCLUDED = b"Saffron, canyon, velvet cello. Saffron canyon velvet cello."
KEY = "RECALL_WORKDAY_INCLUDED_ASR"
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
    def run_stub(self, output, exit_code=0, transcript=None):
        with patch("subprocess.check_output", side_effect=["a" * 40, "hidden path"]), patch(
            "subprocess.Popen"
        ) as launch, patch.dict(os.environ, {KEY: "hidden"}):
            child = launch.return_value.__enter__.return_value
            child.returncode = exit_code
            child.communicate.return_value = ("hidden build log\n" + output, None)
            report = RUN(BytesIO(transcript) if transcript is not None else None)
        self.assertEqual(launch.call_args.args[0][-2:], ["--filter", "syntheticWorkday"])
        self.assertGreater(child.communicate.call_args.kwargs["timeout"], 0)
        env = launch.call_args.kwargs["env"]
        if transcript is None:
            self.assertNotIn(KEY, env)
        else:
            self.assertEqual(env[KEY], transcript.decode().strip())
        self.assertNotIn("Saffron", json.dumps(report))
        self.assertNotIn("hidden", json.dumps(report))
        return report

    def test_offline_pass_lists_unmeasured_items(self):
        report = self.run_stub(row())
        self.assertEqual(report["status"], "pass")
        self.assertEqual(report["transcript_input"], "fixed")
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

    def test_included_transcript_requires_matching_evidence(self):
        report = self.run_stub(row(included_asr_words=8), transcript=INCLUDED + b"\n")
        self.assertEqual(report["status"], "pass")
        self.assertEqual(report["transcript_input"], "included_asr_stdin")
        self.assertIn("asr", report["skipped"])
        self.assertEqual(self.run_stub(row(included_asr_words=8))["status"], "fail")
        for output in [row(), row(included_asr_words=7), row(included_asr_words=8, excluded_hits=1)]:
            self.assertEqual(self.run_stub(output, transcript=INCLUDED)["status"], "fail")

    def test_rejects_non_fixture_input_before_launch(self):
        with patch("subprocess.Popen") as launch:
            for data in [
                b"", b"hidden", INCLUDED + b" hidden", INCLUDED + b"\xff",
                INCLUDED * 3, INCLUDED.replace(b"canyon", b"moonstone"),
                INCLUDED.replace(b". ", b"\n"), INCLUDED + b" " * 128,
            ]:
                report = RUN(BytesIO(data))
                self.assertEqual(report["failure"], "invalid_synthetic_transcript")
                self.assertNotIn("hidden", json.dumps(report))
            launch.assert_not_called()

    def test_timeout_fails_without_child_output(self):
        timeout = subprocess.TimeoutExpired("hidden command", 1800, output="hidden log")
        with patch("subprocess.check_output", side_effect=["a" * 40, ""]), patch(
            "subprocess.Popen"
        ) as launch, patch("os.killpg") as stop:
            child = launch.return_value.__enter__.return_value
            child.communicate.side_effect = timeout
            child.returncode = None
            child.pid = 123
            report = RUN()
        self.assertTrue(launch.call_args.kwargs["start_new_session"])
        stop.assert_called_once_with(child.pid, signal.SIGKILL)
        self.assertEqual(report["status"], "fail")
        self.assertEqual(report["failure"], "timeout")
        self.assertNotIn("hidden", json.dumps(report))

    def test_control_c_stops_the_spawned_group(self):
        with patch("subprocess.check_output", side_effect=["a" * 40, ""]), patch(
            "subprocess.Popen"
        ) as launch, patch("os.killpg") as stop:
            launch.return_value.__exit__.return_value = False
            child = launch.return_value.__enter__.return_value
            child.communicate.side_effect = KeyboardInterrupt
            child.returncode = None
            with self.assertRaises(KeyboardInterrupt):
                RUN()
        stop.assert_called_once_with(child.pid, signal.SIGKILL)


if __name__ == "__main__":
    unittest.main()
