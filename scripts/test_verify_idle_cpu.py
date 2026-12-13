import csv
from datetime import datetime, timedelta, timezone
import json
from pathlib import Path
import runpy
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest

verify = runpy.run_path(str(Path(__file__).with_name("verify_idle_cpu.py")))["verify"]


def time_at(seconds):
    return (datetime(2026, 1, 1, tzinfo=timezone.utc) + timedelta(seconds=seconds)).isoformat()


class IdleCpuTests(unittest.TestCase):
    def setUp(self):
        directory = TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.path = Path(directory.name) / "synthetic.csv"
        self.rows = [
            dict(time_utc=time_at(t), elapsed_s=t, interval_s=10, app_processes=3,
                 app_cpu_pct_one_core=0.5, idle="true", capture_mode="screen-only",
                 build="abcdef0", note="hidden")
            for t in range(10, 601, 10)
        ]
        app = dict(cpu_cores=4, app_pid=10, recall_running=True, app_version="1.0 (build 1.0)")
        self.start = dict(app, mode="app", planned_minutes=10, interval_s=10,
                          time_utc=time_at(0), stop_reason="finished", note="hidden")
        self.end = dict(app, time_utc=time_at(601))

    def write(self):
        with self.path.open("w", newline="") as handle:
            writer = csv.DictWriter(handle, fieldnames=self.rows[0])
            writer.writeheader()
            writer.writerows(self.rows)
        self.path.with_suffix(".json").write_text(json.dumps(dict(start=self.start, end=self.end)))

    def run_cli(self, expected_exit):
        self.write()
        result = subprocess.run(
            [sys.executable, "-B", Path(__file__).with_name("verify_idle_cpu.py"), self.path],
            capture_output=True, text=True, timeout=10,
        )
        self.assertEqual(result.returncode, expected_exit)
        self.assertEqual(result.stderr, "")
        self.assertNotIn("hidden", result.stdout)
        return json.loads(result.stdout)

    def test_weighted_process_tree_cpu_and_separate_modes(self):
        self.rows[0].update(elapsed_s=9.5, interval_s=9.5, app_cpu_pct_one_core=6.5)
        self.rows[1].update(interval_s=10.5)
        for mode in ["screen-only", "mic+screen"]:
            for row in self.rows:
                row["capture_mode"] = mode
            report = self.run_cli(0)
            self.assertEqual(report["status"], "pass")
            self.assertEqual(report["capture_mode"], mode)
            self.assertEqual(report["build"], "abcdef0")
            self.assertEqual(report["average_cpu_pct_one_core"], 0.595)
            self.assertEqual(report["peak_cpu_pct_one_core"], 6.5)
            self.assertEqual(report["duration_s"], 600)
            self.assertEqual(report["top_five_stacks"], "separate_evidence_required")

    def test_impossible_peak_cannot_hide_in_a_low_mean(self):
        self.start["interval_s"] = 1
        self.rows = [dict(self.rows[0], time_utc=time_at(t), elapsed_s=t,
                          interval_s=1, app_cpu_pct_one_core=0) for t in range(1, 601)]
        for peak in [500, 400.01]:
            self.rows[0]["app_cpu_pct_one_core"] = peak
            report = self.run_cli(1)
            self.assertLess(report["average_cpu_pct_one_core"], 1)
            self.assertIn("cpu_exceeds_capacity", report["reasons"])
        self.rows[0]["app_cpu_pct_one_core"] = 400
        self.assertEqual(self.run_cli(0)["status"], "pass")

    def test_rounded_elapsed_and_intervals_must_admit_a_common_timeline(self):
        self.rows[0].update(interval_s=10.04)
        self.rows[1].update(interval_s=9.96)
        self.assertEqual(self.run_cli(0)["status"], "pass")
        self.rows[0].update(interval_s=10.06)
        self.rows[1].update(interval_s=9.94)
        self.assertEqual(self.run_cli(1)["status"], "incomplete")

    def test_target_is_strict(self):
        for row in self.rows:
            row.update(app_cpu_pct_one_core=1, app_cpu_pct_all_cores=0.1)
        self.assertEqual(self.run_cli(1)["status"], "fail")

    def test_unannotated_sampler_data_reports_cpu_without_idle_claims(self):
        for row in self.rows:
            for key in ["build", "idle", "capture_mode"]:
                del row[key]
        self.start["note"] = "idle screen-only abcdef0"
        report = self.run_cli(1)
        self.assertEqual(report["status"], "incomplete")
        self.assertEqual(report["average_cpu_pct_one_core"], 0.5)
        self.assertEqual(report["reasons"], [
            "build_missing_or_mixed", "idle_unverified", "mode_missing_or_mixed",
        ])

    def test_comparison_cannot_pass_acceptance(self):
        self.rows = self.rows[:18]
        self.start["planned_minutes"] = 3
        self.end["time_utc"] = time_at(181)
        self.assertEqual(self.run_cli(1)["status"], "comparison_only")
        self.rows[-1].update(elapsed_s=179.99, interval_s=9.99)
        self.assertEqual(self.run_cli(1)["status"], "incomplete")

    def test_short_acceptance_and_truncated_run(self):
        self.rows[-1].update(elapsed_s=599.99, interval_s=9.99)
        self.assertEqual(self.run_cli(1)["status"], "incomplete")
        del self.rows[-1]
        self.assertEqual(self.run_cli(1)["status"], "incomplete")

    def test_one_bad_interval_disqualifies_run(self):
        for key, value in [
            ("idle", "false"), ("idle", ""), ("capture_mode", "mic+screen"),
            ("capture_mode", "hidden"), ("build", "1234567"), ("build", "hidden"),
            ("time_utc", time_at(125)), ("time_utc", time_at(100)),
            ("interval_s", 0), ("interval_s", 9), ("elapsed_s", 90),
            ("app_cpu_pct_one_core", "nan"), ("app_cpu_pct_one_core", "inf"),
            ("app_cpu_pct_one_core", -1), ("app_cpu_pct_one_core", ""),
            ("app_processes", 0), ("app_processes", ""),
        ]:
            with self.subTest(key=key, value=value):
                previous = self.rows[10][key]
                self.rows[10][key] = value
                self.write()
                report = verify(self.path)
                self.assertEqual(report["status"], "incomplete")
                self.assertNotIn("hidden", json.dumps(report))
                self.rows[10][key] = previous
        del self.rows[10]
        self.assertEqual(self.run_cli(1)["status"], "incomplete")

    def test_metadata_must_match(self):
        for target, key, value in [
            (self.start, "cpu_cores", 0), (self.end, "cpu_cores", 8),
            (self.start, "cpu_cores", True), (self.end, "cpu_cores", 4.0),
            (self.start, "mode", "baseline"), (self.start, "stop_reason", "stopped"),
            (self.start, "planned_minutes", 11), (self.start, "interval_s", 5),
            (self.end, "app_version", "unknown"), (self.end, "app_pid", 12),
            (self.start, "interval_s", "10"), (self.end, "time_utc", time_at(1000)),
            (self.end, "recall_running", False), (self.end, "time_utc", time_at(599)),
        ]:
            with self.subTest(key=key):
                previous = target[key]
                target[key] = value
                self.write()
                self.assertEqual(verify(self.path)["status"], "incomplete")
                target[key] = previous

    def test_missing_core_count_cannot_pass(self):
        del self.end["cpu_cores"]
        self.assertIn("unverified_core_count", self.run_cli(1)["reasons"])

    def test_missing_or_malformed_input(self):
        self.assertEqual(verify(self.path)["status"], "incomplete")
        self.write()
        original = self.path.read_text()
        for data in ["", original.replace("note", "idle"), original + "hidden\n"]:
            self.path.write_text(data)
            self.assertEqual(verify(self.path)["status"], "incomplete")
        self.path.write_text(original)
        self.path.with_suffix(".json").write_text('{"hidden":')
        self.assertEqual(verify(self.path)["status"], "incomplete")


if __name__ == "__main__":
    unittest.main()
