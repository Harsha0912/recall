from contextlib import redirect_stdout
import copy
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import compare_offline as runner
import test_verify_audio_replay


def distribution(n):
    return dict(low=n, median=n, p95=n, high=n)


def report():
    replay = test_verify_audio_replay.PairedReplayTests()
    replay.setUp()
    audio = test_verify_audio_replay.summarize(list(replay.rows.values()))
    sessions = [
        dict(rows=n, mode=m, schema=0 if m == "none" else 1000, instructions=0 if m == "none" else 60,
             briefing=20 if m == "json" else 0, success=1 if m == "none" else 5, duplicates=0,
             incremental=distribution(0 if m == "none" else 1200), session=distribution(1500))
        for n in runner.SIZES for m in ("none", "json", "findings")
    ]
    previews = [
        dict(rows=n, group="quality" if n != 2075 else "stress", calls=c, within_budget=c,
             default=dict(input=distribution(10), output=distribution(40), total=distribution(50)))
        for n, c in ((8, 25), (128, 25), (2048, 25), (2075, 15))
    ]
    data = dict(
        revision="a" * 40, status="pass", dirty=False, suite="full", synthetic=True, models="disabled",
        mode="keyword", skipped=sorted(runner.SKIPPED), passed_tests=sorted(runner.TESTS),
        fixture_sha256=dict.fromkeys(("day", "requests", "truth", "held"), "b" * 64),
        workday=dict(fixture="workday-v1", transcript_input="fixed", queries=4, search_correct=4,
                     mcp_correct=4, excluded_hits=0, storage_and_exclusion=1, missing_events=0,
                     cpu_us=500000, elapsed_us=1000000, test_process_peak_rss_bytes=1024),
        audio=audio, tokens=dict(encoding="o200k_base", sessions=sessions, previews=previews),
        privacy=dict(timed_storage="pass", reader_reload="pass"),
        timings_s=dict(base_swift=4, held_swift=3, total=10),
        grader_tests=dict(message_evidence=4, paired_words=8),
    )
    for split, offset, n, empty in (("base", 0, 13, 3), ("held", 16, 6, 2)):
        row = dict(split=split, ranks={f"q{i + offset:02}": 1 for i in range(n)},
                   negatives={f"q{i + offset + n:02}": True for i in range(empty)},
                   positive=n, unsafe=0, stale=0, duplicates=0, retrieval_pass=True,
                   top1_median_ms=1, top1_max_ms=4, top={"1": n, "3": n, "5": n})
        data[split] = dict(panel=row, mcp=copy.deepcopy(row), retrieval_pass=True)
    return data


class Comparison(unittest.TestCase):
    def setUp(self):
        self.a = report()
        self.b = copy.deepcopy(self.a)
        self.b["revision"] = "c" * 40

    def compare(self, expected):
        with tempfile.TemporaryDirectory() as folder:
            paths = [Path(folder) / k for k in ("baseline", "candidate")]
            for path, data in zip(paths, [self.a, self.b]):
                path.write_text(json.dumps(data))
            stream = io.StringIO()
            with redirect_stdout(stream):
                code = runner.main(paths)
            result = json.loads(stream.getvalue())
            self.assertEqual(result["status"], expected, result.get("cause"))
            self.assertEqual(code, {"pass": 0, "hold": 1, "inconclusive": 2}[expected])
            self.assertFalse(result["release_cleared"])
            return result

    def test_pass_and_lost_first_with_passing_aggregate(self):
        self.compare("pass")
        row = self.b["base"]["panel"]
        row["ranks"]["q00"] = 2
        row["top"]["1"] = 12
        result = self.compare("hold")
        self.assertTrue(result["questions"]["base"]["panel"]["ranks"]["q00"]["lost"])
        self.assertFalse(result["questions"]["base"]["mcp"]["ranks"]["q00"]["lost"])

    def test_known_miss_and_repair(self):
        for data in (self.a, self.b):
            data.update(status="fail", failure="score_failed")
            split = data["held"]
            row = split["mcp"]
            row["ranks"]["q16"] = None
            row["top"] = dict.fromkeys(("1", "3", "5"), 5)
            row["retrieval_pass"] = split["retrieval_pass"] = False
        result = self.compare("hold")
        self.assertEqual(result["existing"], ["retrieval"])
        self.assertEqual(result["regressions"], [])
        self.b = report()
        self.assertEqual(self.compare("pass")["resolved"], ["retrieval"])

    def test_interrupted_and_incompatible(self):
        for change in [dict(failure="base_swift_timeout"), dict(dirty=True), dict(suite="fast"),
                       dict(models="light"), dict(tokens={}), dict(passed_tests=[]),
                       dict(fixture_sha256=dict(self.a["fixture_sha256"], truth="e" * 64))]:
            self.b = dict(self.a, **change)
            self.compare("inconclusive")

    def test_protected_stale_duplicate_and_nonempty_controls(self):
        for key in ("unsafe", "stale", "duplicates", "negatives"):
            self.b = copy.deepcopy(self.a)
            row = self.b["base"]["mcp"]
            if key == "negatives":
                row[key]["q13"] = False
            else:
                row[key] = 1
            row["retrieval_pass"] = self.b["base"]["retrieval_pass"] = False
            self.b.update(status="fail", failure="score_failed")
            self.compare("hold")

    def test_forged_totals_and_bad_types(self):
        self.b["base"]["panel"]["ranks"]["q00"] = None
        self.compare("inconclusive")
        self.b["base"]["panel"]["ranks"]["q00"] = True
        self.compare("inconclusive")

    def test_privacy_loss_mcp_and_audio(self):
        for group, field in (("privacy", "reader_reload"), ("workday", "missing_events"),
                             ("workday", "mcp_correct")):
            self.b = copy.deepcopy(self.a)
            self.b[group][field] = 1 if group == "workday" else "fail"
            self.b.update(status="fail", failure="score_failed")
            self.compare("hold")
        self.b = copy.deepcopy(self.a)
        self.b["audio"]["cases"]["paired.system"].update(excluded_samples=1, **{"pass": False})
        self.b["audio"]["pass"] = False
        self.b.update(status="fail", failure="score_failed")
        self.compare("hold")

    def test_both_sides_require_valid_controls_and_delays(self):
        for side in ("a", "b"):
            for path, value in [
                ("privacy/reader_reload", None), ("privacy/timed_storage", False),
                ("audio/control_rejected", None), ("audio/control_rejected", 1),
                ("audio/cases/restart.mic/first_retained_ms", None),
                ("audio/cases/broken.mic/wrong_route", 0),
                ("audio/cases/leaked.system/pass", 0),
                ("audio/cases/leaked.mic/first_retained_ms", None),
                ("audio/cases/paired.system/pass", False), ("audio/pass", None),
                ("privacy/reader_reload", "fail"), ("workday/missing_events", 1),
                ("base/mcp/negatives/q13", None), ("status", "fail"),
            ]:
                with self.subTest(side=side, path=path):
                    self.a, self.b = report(), report()
                    target = getattr(self, side)
                    *parts, key = path.split("/")
                    for part in parts:
                        target = target[part]
                    target[key] = value
                    self.compare("inconclusive")

    def test_token_totals_must_be_possible_on_both_sides(self):
        for side in ("a", "b"):
            for part, value in (("input", 900), ("output", 70), ("total", 90)):
                self.a, self.b = report(), report()
                getattr(self, side)["tokens"]["previews"][0]["default"][part]["high"] = value
                self.compare("inconclusive")
        self.a, self.b = report(), report()
        metrics = self.a["tokens"]["previews"][0]["default"]
        metrics["input"]["high"] = 20
        metrics["output"]["high"] = 70
        metrics["total"]["high"] = 80
        self.compare("inconclusive")
        metrics["total"]["p95"] = 60
        self.compare("pass")

    def test_session_costs_and_nearest_ranks_on_both_sides(self):
        for side in ("a", "b"):
            for case in ("schema", "overhead", "low", "median", "offset", "session", "stress", "budget"):
                with self.subTest(side=side, case=case):
                    self.a, self.b = report(), report()
                    tokens = getattr(self, side)["tokens"]
                    row = tokens["sessions"][1]
                    preview = tokens["previews"][-1]
                    if case == "schema":
                        row["schema"] = 5500
                    elif case == "overhead":
                        row["schema"] = 1110
                    elif case == "low":
                        row["session"]["low"] = 1
                    elif case == "median":
                        row["incremental"].update(low=1199, median=1199.5)
                        row["session"].update(low=1499, median=1499.5)
                    elif case == "offset":
                        row["session"]["low"] = 1499
                    elif case == "session":
                        row["incremental"]["high"] += 1
                        row["session"]["high"] += 1
                    elif case == "stress":
                        preview["default"]["input"]["high"] = 20
                        preview["default"]["total"]["high"] = 60
                    else:
                        preview["default"]["output"].update(p95=491, high=491)
                        preview["default"]["total"].update(p95=501, high=501)
                        preview["within_budget"] = 7
                        getattr(self, side).update(status="fail", failure="score_failed")
                    self.compare("inconclusive")

    def test_mode_specific_offsets_and_variable_rounds(self):
        control, history, findings = self.b["tokens"]["sessions"][:3]
        control["session"] = distribution(42)
        history["incremental"].update(low=1120, median=1150)
        history["session"] = dict(low=1165, median=1195, p95=1245, high=1245)
        findings["session"] = distribution(1246)
        self.compare("pass")

    def test_new_issue_in_same_category_and_true_repair(self):
        for data, path in ((self.a, "panel"), (self.b, "mcp")):
            data.update(status="fail", failure="score_failed")
            data["base"]["retrieval_pass"] = False
            data["base"][path].update(unsafe=1, retrieval_pass=False)
        result = self.compare("hold")
        self.assertEqual(result["existing"], [])
        self.assertEqual(result["checks"]["regressions"], ["privacy.unsafe.base.mcp"])
        self.assertEqual(result["checks"]["resolved"], ["privacy.unsafe.base.panel"])
        self.b["base"]["panel"].update(unsafe=1, stale=1, retrieval_pass=False)
        result = self.compare("hold")
        self.assertEqual(result["checks"]["existing"], ["privacy.unsafe.base.panel"])
        self.assertIn("privacy.stale.base.panel", result["checks"]["regressions"])
        self.b = report()
        self.assertEqual(self.compare("pass")["resolved"], ["privacy"])

    def test_missing_or_excessive_tokens_and_mismatched_audio(self):
        self.b["tokens"]["previews"].pop()
        self.compare("inconclusive")
        self.b = copy.deepcopy(self.a)
        preview = self.b["tokens"]["previews"][1]
        preview["default"]["total"]["high"] = 501
        preview["default"]["output"]["high"] = 491
        preview["within_budget"] = 24
        self.b.update(status="fail", failure="score_failed")
        self.assertEqual(self.compare("hold")["regressions"], ["tokens"])
        self.b["audio"]["inputs"] = "f" * 64
        self.compare("inconclusive")

    def test_tolerance_boundaries(self):
        self.b["workday"]["cpu_us"] = 625000
        self.b["audio"]["cases"]["restart.mic"]["first_retained_ms"] = 200
        self.compare("pass")
        self.b["workday"]["cpu_us"] += 1
        self.b["audio"]["cases"]["restart.mic"]["first_retained_ms"] += 1
        self.assertEqual(self.compare("hold")["regressions"], ["audio", "resources"])


if __name__ == "__main__":
    unittest.main()
