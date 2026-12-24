from __future__ import annotations

import csv
import json
import os
import runpy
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

import measure_resources as m

FIXTURE = HERE.parent / "bench" / "resources" / "fixtures" / "sample-run.csv"
LIVE = os.environ.get("MEASURE_RESOURCES_LIVE") == "1"


class CounterTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)

    def test_non_nanosecond_mach_clock_and_missing_disk_sample(self):
        def timebase(pointer):
            pointer._obj.numer, pointer._obj.denom = 125, 3
            return 0

        with mock.patch("ctypes.CDLL") as library:
            library.return_value.mach_timebase_info.side_effect = timebase
            module = runpy.run_path(str(HERE / "measure_resources.py"))
        read = module["ProcessReading"]
        usage = m.RusageInfoV6(ri_user_time=18_000_000, ri_system_time=6_000_000)
        task = m.ProcTaskInfo()
        before = read(1, m.RusageInfoV6(), task)
        after = read(1, usage, task)
        self.assertAlmostEqual(after.cpu_seconds, 1)
        with mock.patch.object(Path, "stat", side_effect=PermissionError(13, "denied")), mock.patch(
            "subprocess.run"
        ) as du:
            self.check_cpu_row(before, after)
            du.assert_not_called()
        with mock.patch("subprocess.run", return_value=subprocess.CompletedProcess([], 1, stdout="")):
            self.check_cpu_row(before, after)

    def check_cpu_row(self, before, after):
        path = self.root / "sample.csv"
        battery = dict.fromkeys(("power_source", "battery_pct", "battery_state", "battery_mah",
                                 "battery_voltage_mv", "battery_amperage_ma", "battery_discharge_w"))
        with mock.patch.multiple(
            m, read_tree=mock.Mock(side_effect=[{1: before}, {1: after}]),
            read_battery=lambda: battery, system_cpu_ticks=lambda: (0, 0), mach_now=lambda: 0,
            own_cpu_seconds=lambda: 0, thermal_state=lambda: "ok", gpu_utilization=lambda: None,
            screenpipe_running=lambda: False, time=mock.Mock(monotonic=mock.Mock(side_effect=[0, 0, 100])),
        ), mock.patch("signal.signal"), mock.patch("builtins.print") as output:
            m.sample_loop({"pid": 1}, self.root, 2, 100, path, 8)
        self.assertIn("data unavailable", output.call_args.args[0])
        with path.open() as handle:
            row, = csv.DictReader(handle)
        self.assertEqual(float(row["app_cpu_pct_one_core"]), 1)
        self.assertEqual(float(row["app_cpu_pct_all_cores"]), 0.125)
        self.assertEqual([row[k] for k in m.CSV_COLUMNS if k.startswith("disk_")], [""] * 5)

    def disk(self, sizes, code=0):
        output = "".join(f"{size}\t{self.root / name}\n" for name, size in sizes.items())
        with mock.patch("subprocess.run", return_value=subprocess.CompletedProcess([], code, stdout=output)):
            return m.disk_usage_kb(self.root)

    def test_zero_is_distinct_from_missing_or_partial_measurements(self):
        self.assertEqual(self.disk({"": 0})["total"], 0)
        self.assertIsNone(self.disk({}))
        self.assertIsNone(m.disk_usage_kb(self.root / "absent"))
        with mock.patch("subprocess.run", side_effect=subprocess.TimeoutExpired("du", 10)):
            self.assertIsNone(m.disk_usage_kb(self.root))
        self.assertIsNone(self.disk({"": 10}, code=1))
        (self.root / "test.db").touch()
        self.assertIsNone(self.disk({"": 10}))
        self.assertIsNone(self.disk({"": 10, "test.db": 20}))

    def test_media_permission_error_skips_du(self):
        with mock.patch.object(Path, "stat", side_effect=PermissionError(13, "denied")), mock.patch(
            "subprocess.run"
        ) as du:
            self.assertIsNone(m.disk_usage_kb(self.root))
        du.assert_not_called()

    def test_malformed_and_duplicate_disk_records(self):
        for output in (f"invalid\t{self.root}\n", f"0\t{self.root}\n" * 2):
            with mock.patch("subprocess.run", return_value=subprocess.CompletedProcess([], 0, stdout=output)):
                self.assertIsNone(m.disk_usage_kb(self.root))

    def test_wal_checkpoint_preserves_allocated_database_size(self):
        for name in ("test.db", "test.db-wal", "test.db-shm"):
            (self.root / name).touch()
        for name in ("media/audio", "media/video"):
            (self.root / name).mkdir(parents=True)
        for wal in (64, 0):
            sizes = {"": 1024, "test.db": 264 - wal, "test.db-wal": wal, "test.db-shm": 8,
                     "media/audio": 128, "media/video": 512}
            self.assertEqual(self.disk(sizes), dict(total=1024, database=272, audio=128, video=512, other=112))

    def test_missing_disk_endpoints_do_not_shorten_the_run(self):
        for index in (0, -1):
            rows, start, end = m.read_run(FIXTURE)
            rows[index]["disk_total_mb"] = ""
            summary = m.summarize(rows, start, end)
            self.assertIsNone(summary["disk_mb_per_hour"]["total"])
            self.assertIn("| total | n/a |", m.render_markdown(summary, start, end, FIXTURE.name))
        rows, start, end = m.read_run(FIXTURE)
        rows[2]["disk_total_mb"] = ""
        self.assertAlmostEqual(m.summarize(rows, start, end)["disk_mb_per_hour"]["total"], 360)


class SummaryMathTest(unittest.TestCase):
    def setUp(self):
        rows, start, end = m.read_run(FIXTURE)
        self.rows, self.start, self.end = rows, start, end
        self.summary = m.summarize(rows, start, end)

    def test_fixture_has_the_current_columns(self):
        with open(FIXTURE, newline="") as handle:
            self.assertEqual(next(csv.reader(handle)), m.CSV_COLUMNS)

    def test_cpu_average_weights_each_sample_by_its_seconds(self):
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
        disk = self.summary["disk_mb_per_hour"]
        self.assertAlmostEqual(disk["total"], 360)
        self.assertAlmostEqual(disk["database"], 144)
        self.assertAlmostEqual(disk["audio"], 216)
        self.assertAlmostEqual(disk["video"], 0)
        self.assertAlmostEqual(disk["other"], 0)

    def test_battery_drain_on_battery(self):
        self.assertTrue(self.summary["battery_measurable"])
        self.assertAlmostEqual(self.summary["battery_mah_per_hour"], 1800)
        self.assertAlmostEqual(self.summary["battery_pct_per_hour"], 72)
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
        self.assertIn("the Mac was on AC power for 1 of 5 samples. On AC", text)
        self.assertNotIn("could not be read", text)

    def test_an_unread_power_source_is_not_called_ac(self):
        for source in ("unknown", ""):
            rows = [dict(row) for row in self.rows]
            rows[2]["power_source"] = source
            summary = m.summarize(rows, self.start, self.end)
            self.assertFalse(summary["battery_measurable"])
            self.assertIsNone(summary["battery_mah_per_hour"])
            text = m.render_markdown(summary, self.start, self.end, "unread.csv")
            self.assertIn("the power source could not be read for 1 of 5 samples.", text)
            self.assertNotIn("on AC power", text)
            self.assertNotIn("Unplug", text)
        rows[3]["power_source"] = "AC Power"
        text = m.render_markdown(m.summarize(rows, self.start, self.end), self.start, self.end, "both.csv")
        self.assertIn("on AC power for 1 of 5 samples and the power source could not be read for 1 of 5", text)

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
            rows[-1]["disk_total_mb"] = ""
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
        self.assertIn("| Data folder, MB per hour | 360.0 | n/a | n/a |", text)

    def test_cpu_used_between_readings(self):
        class Fake:
            def __init__(self, cpu, started):
                self.cpu_seconds, self.started_at_ticks = cpu, started

        before = {1: Fake(10.0, 100), 2: Fake(5.0, 100), 3: Fake(1.0, 100)}
        now = {
            1: Fake(12.0, 100),
            2: Fake(0.5, 900),
            4: Fake(0.25, 950),
            5: Fake(9.0, 50),
        }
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
        text = m.write_summary(csv_path)
        self.assertIn("Samples: 0 over 0.0 minutes", text)
        self.assertIn("Battery drain cannot be measured on this run: there were no samples.", text)
        self.assertNotIn("on AC power", text)
        self.assertNotIn("on AC power", m.compare(csv_path, csv_path))


@unittest.skipUnless(LIVE, "live sampler test; run scripts/measure-resources.sh --self-test")
class LiveSamplerTest(unittest.TestCase):
    BUSY_LOOP = (
        "import sys, time\n"
        "end = time.time() + float(sys.argv[2])\n"
        "next_write = time.time()\n"
        "with open(sys.argv[1], 'wb') as out:\n"
        "    while time.time() < end:\n"
        "        spin = time.time()\n"
        "        while time.time() - spin < 0.5:\n"
        "            pass\n"
        "        time.sleep(0.5)\n"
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

        audio = summary["disk_mb_per_hour"]["audio"]
        self.assertIsNotNone(audio, "audio disk growth unavailable")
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
