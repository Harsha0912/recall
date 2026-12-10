"""Tests for measure_resources.py.

  /usr/bin/python3 scripts/test_measure_resources.py      # summary math only, under a second
  scripts/measure-resources.sh --self-test                # also the live sampler, about 30 s

The math tests read a made-up run in bench/resources/fixtures/ whose answers
were worked out by hand. CI runs only those.

The live tests start real processes: a Python loop that keeps one core busy
half the time and writes 1 MB a second into a fake data folder, then a plain
`sleep`. They run only when MEASURE_RESOURCES_LIVE=1, which --self-test sets.
They never touch Recall, its data folder or any other app.
"""

from __future__ import annotations

import csv
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import measure_resources as m  # noqa: E402

FIXTURE = HERE.parent / "bench" / "resources" / "fixtures" / "sample-run.csv"
LIVE = os.environ.get("MEASURE_RESOURCES_LIVE") == "1"


class SummaryMathTest(unittest.TestCase):
    """Checks every number in the summary against hand-worked answers."""

    def setUp(self):
        rows, start, end = m.read_run(FIXTURE)
        self.rows, self.start, self.end = rows, start, end
        self.summary = m.summarize(rows, start, end)

    def test_fixture_has_the_current_columns(self):
        with open(FIXTURE, newline="") as handle:
            self.assertEqual(next(csv.reader(handle)), m.CSV_COLUMNS)

    def test_cpu_average_weights_each_sample_by_its_seconds(self):
        # Samples 1, 2, 3, 4 cover 10 s each and 10 covers 20 s:
        # (10 + 20 + 30 + 40 + 200) / 60 = 5.0, not the plain mean of 4.0.
        cpu = self.summary["app_cpu_one_core"]
        self.assertAlmostEqual(cpu["average"], 5.0)
        self.assertEqual(cpu["median"], 3)
        self.assertEqual(cpu["p95"], 10)
        self.assertEqual(cpu["max"], 10)

    def test_memory_average_and_peak(self):
        footprint = self.summary["app_footprint_mb"]
        self.assertAlmostEqual(footprint["average"], (20 + 21 + 22 + 23) * 10 / 60 + 30 * 20 / 60)
        self.assertEqual(footprint["max"], 30)

    def test_percentile_is_nearest_rank(self):
        self.assertEqual(m.percentile(list(range(1, 21)), 0.95), 19)
        self.assertEqual(m.percentile(list(range(1, 361)), 0.95), 342)
        self.assertEqual(m.percentile([7.0], 0.95), 7.0)

    def test_disk_growth_is_scaled_to_one_hour(self):
        # 5 MB between the first sample (10 s) and the last (60 s): 5 / 50 s * 3600.
        disk = self.summary["disk_mb_per_hour"]
        self.assertAlmostEqual(disk["total"], 360)
        self.assertAlmostEqual(disk["database"], 144)
        self.assertAlmostEqual(disk["audio"], 216)
        self.assertAlmostEqual(disk["video"], 0)
        self.assertAlmostEqual(disk["other"], 0)

    def test_battery_drain_on_battery(self):
        self.assertTrue(self.summary["battery_measurable"])
        # 25 mAh and 1% in 50 s.
        self.assertAlmostEqual(self.summary["battery_mah_per_hour"], 1800)
        self.assertAlmostEqual(self.summary["battery_pct_per_hour"], 72)
        # (10 W * 40 s + 13 W * 20 s) / 60 s.
        self.assertAlmostEqual(self.summary["battery_discharge_w"]["average"], 11.0)

    def test_cpu_target_line(self):
        self.assertTrue(self.summary["under_cpu_target"])
        text = m.render_markdown(self.summary, self.start, self.end, FIXTURE.name)
        self.assertIn("Average CPU under 10% of one core: yes, average 5.00% of one core.", text)
        self.assertIn("Short trial (1.0 minutes)", text)
        self.assertIn("| M0 Test, 8 GB | light | TBD | 5.0% of one core (p95 10.0%) | 24 MB (peak 30) | 360.0 MB |", text)

    def test_battery_on_ac_is_not_measured(self):
        rows = [dict(row) for row in self.rows]
        rows[2]["power_source"] = "AC Power"
        summary = m.summarize(rows, self.start, self.end)
        self.assertFalse(summary["battery_measurable"])
        self.assertIsNone(summary["battery_mah_per_hour"])
        text = m.render_markdown(summary, self.start, self.end, "ac.csv")
        self.assertIn("Battery drain cannot be measured on this run", text)
        self.assertIn("1 of 5 samples", text)

    def test_compare_subtracts_the_baseline(self):
        folder = Path(tempfile.mkdtemp())
        try:
            baseline = folder / "baseline.csv"
            rows = [dict(row) for row in self.rows]
            for row in rows:
                row["system_cpu_pct_all_cores"] = "5"
                row["battery_discharge_w"] = "8"
                for name in m.CSV_COLUMNS:
                    if name.startswith("app_"):
                        row[name] = ""
            with open(baseline, "w", newline="") as handle:
                writer = csv.DictWriter(handle, fieldnames=m.CSV_COLUMNS)
                writer.writeheader()
                writer.writerows(rows)
            meta = json.loads(FIXTURE.with_suffix(".json").read_text())
            meta["start"]["mode"] = "baseline"
            baseline.with_suffix(".json").write_text(json.dumps(meta))
            text = m.compare(FIXTURE, baseline)
        finally:
            shutil.rmtree(folder)
        self.assertIn("| Whole Mac CPU, % of all cores | 20.00 | 5.00 | 15.00 |", text)
        self.assertIn("| Battery power, W | 11.00 | 8.00 | 3.00 |", text)

    def test_cpu_used_between_readings(self):
        class Fake:
            def __init__(self, cpu, started):
                self.cpu_seconds, self.started_at_ticks = cpu, started

        before = {1: Fake(10.0, 100), 2: Fake(5.0, 100), 3: Fake(1.0, 100)}
        now = {
            1: Fake(12.0, 100),  # the app: 2 s used
            2: Fake(0.5, 900),  # pid 2 was reused by a new helper started after: counts 0.5
            4: Fake(0.25, 950),  # a new helper: counts in full
            5: Fake(9.0, 50),  # older than the last reading but not seen: counts nothing
        }  # pid 3 exited: its last slice is lost
        self.assertAlmostEqual(m.used_since(now, before, 500, "cpu_seconds"), 2.75)

    def test_ioreg_negative_current(self):
        self.assertEqual(m.signed("18446744073709550616"), -1000)
        self.assertEqual(m.signed("1250"), 1250)
        self.assertIsNone(m.signed(None))


class AppGoneBeforeFirstSampleTest(unittest.TestCase):
    def test_summary_is_still_written(self):
        folder = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, folder)
        csv_path = folder / "run.csv"
        with mock.patch.object(m, "read_tree", return_value=None), mock.patch("signal.signal"):
            reason = m.sample_loop({"pid": 1}, folder, 1, 1, csv_path, 8)
        self.assertEqual(reason, "the app was gone before the first sample")
        self.assertIn("Samples: 0 over 0.0 minutes", m.write_summary(csv_path))


@unittest.skipUnless(LIVE, "live sampler test; run scripts/measure-resources.sh --self-test")
class LiveSamplerTest(unittest.TestCase):
    """Runs the real sampler against processes this test starts."""

    BUSY_LOOP = (
        "import sys, time\n"
        "end = time.time() + float(sys.argv[2])\n"
        "next_write = time.time()\n"
        "with open(sys.argv[1], 'wb') as out:\n"
        "    while time.time() < end:\n"
        "        spin = time.time()\n"
        "        while time.time() - spin < 0.05:\n"
        "            pass\n"
        "        time.sleep(0.05)\n"
        "        if time.time() >= next_write:\n"
        "            out.write(b'x' * 1_000_000)\n"
        "            out.flush()\n"
        "            next_write += 1\n"
    )

    def setUp(self):
        self.folder = Path(tempfile.mkdtemp())
        self.data = self.folder / "data"
        (self.data / "media" / "audio").mkdir(parents=True)
        (self.data / "recall.db").write_bytes(b"\0" * 100_000)

    def tearDown(self):
        shutil.rmtree(self.folder)

    def start_child(self, command: list[str]) -> subprocess.Popen:
        child = subprocess.Popen(command)
        # Reap the child as soon as it exits. Otherwise it stays a zombie that
        # the kernel still reports, and the sampler would never see it quit.
        threading.Thread(target=child.wait, daemon=True).start()
        return child

    def sampler(self, *extra: str) -> list[str]:
        return [sys.executable, str(HERE / "measure_resources.py"), "--data-dir", str(self.data),
                "--out", str(self.folder / "run.csv"), "--no-status", *extra]

    def read_rows(self) -> list[dict]:
        with open(self.folder / "run.csv", newline="") as handle:
            reader = csv.DictReader(handle)
            self.assertEqual(reader.fieldnames, m.CSV_COLUMNS)
            return list(reader)

    def test_half_busy_process_that_quits(self):
        # Busy half the time for 14 s, while the sampler planned 30 s.
        child = self.start_child([sys.executable, "-c", self.BUSY_LOOP,
                                  str(self.data / "media" / "audio" / "a.bin"), "14"])
        result = subprocess.run(self.sampler("--pid", str(child.pid), "--minutes", "0.5", "--interval", "2"),
                                capture_output=True, text=True, timeout=90)
        self.assertEqual(result.returncode, 0, result.stderr)
        rows = self.read_rows()
        self.assertGreaterEqual(len(rows), 5)

        summary = m.summarize(rows, {}, {})
        cpu = summary["app_cpu_one_core"]["average"]
        print(f"\n  measured {cpu:.1f}% of one core for a loop busy 50% of the time")
        self.assertGreater(cpu, 25)
        self.assertLess(cpu, 75)

        # 1,000,000 bytes a second is 3,600 MB an hour.
        audio = summary["disk_mb_per_hour"]["audio"]
        print(f"  measured {audio:.0f} audio MB per hour for 3600 written")
        self.assertGreater(audio, 2500)
        self.assertLess(audio, 4500)
        self.assertAlmostEqual(summary["disk_mb_per_hour"]["database"], 0)

        sampler = summary["sampler_cpu_one_core"]["average"]
        print(f"  the sampler itself used {sampler:.2f}% of one core at a 2 s interval")
        self.assertLess(sampler, 10)

        meta = json.loads((self.folder / "run.json").read_text())
        self.assertIn("the app quit after", meta["start"]["stop_reason"])
        summary_text = (self.folder / "run.md").read_text()
        self.assertIn("The run ended early: the app quit after", summary_text)

    def test_ctrl_c_still_writes_the_summary(self):
        child = self.start_child(["sleep", "60"])
        try:
            run = subprocess.Popen(self.sampler("--pid", str(child.pid), "--minutes", "1", "--interval", "1"),
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            time.sleep(5)
            run.send_signal(signal.SIGINT)
            _, stderr = run.communicate(timeout=60)
        finally:
            child.kill()
        self.assertEqual(run.returncode, 0, stderr)
        self.assertGreaterEqual(len(self.read_rows()), 2)
        meta = json.loads((self.folder / "run.json").read_text())
        self.assertIn("stopped by SIGINT", meta["start"]["stop_reason"])
        self.assertTrue((self.folder / "run.md").exists())

    def test_baseline_leaves_app_columns_empty(self):
        result = subprocess.run(self.sampler("--baseline", "--minutes", "0.07", "--interval", "2"),
                                capture_output=True, text=True, timeout=60)
        self.assertEqual(result.returncode, 0, result.stderr)
        rows = self.read_rows()
        self.assertGreaterEqual(len(rows), 1)
        self.assertTrue(all(row["app_cpu_pct_one_core"] == "" for row in rows))
        self.assertTrue(all(row["system_cpu_pct_all_cores"] != "" for row in rows))
        self.assertIn("Baseline run", (self.folder / "run.md").read_text())


if __name__ == "__main__":
    unittest.main()
