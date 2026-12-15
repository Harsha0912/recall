import hashlib
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import verify_offline as runner
from test_verify_workday import row


def fixture(name):
    if name == "day":
        return {"events": [dict(id=x, group=x, state="active") for x in ("a", "b")]}
    return {"hit": dict(target="a", split="base"), "empty": dict(target=None, split="base")}


def output(hits=("a",), empty=(), complete=True, ms=1, workday=None):
    rows = [dict(id="hit", hits=["a"], complete=True, ms=1),
            dict(id="empty", hits=[], complete=True, ms=1)]
    lines = [f"✔ Test {name}() passed after 0.01 seconds." for name in runner.FAST]
    lines += [workday or row(), "SEARCH_DAY panel " + json.dumps(rows)]
    rows[0].update(hits=hits, ms=ms)
    rows[1].update(hits=empty, complete=complete)
    return "\n".join(lines + ["SEARCH_DAY mcp " + json.dumps(rows)]) + "\n"


class OfflineTests(unittest.TestCase):
    def setUp(self):
        controls = patch.object(runner, "controls", return_value=4)
        controls.start()
        self.addCleanup(controls.stop)
        self.git = patch.object(runner, "snapshot", return_value={"revision": "a" * 40, "dirty": False})
        self.real_snapshot = runner.snapshot
        self.snapshot = self.git.start()
        self.addCleanup(self.git.stop)
        source = patch.object(runner.score_search_day, "fixture", side_effect=fixture)
        source.start()
        self.addCleanup(source.stop)

    def attempt(self, text, code=0):
        with patch.object(runner, "invoke", return_value=(code, text.encode())) as child:
            report = runner.run(False)
        self.assertNotIn("child-output", json.dumps(report))
        return report, child

    def test_pass_and_no_inherited_model_or_audio(self):
        with patch.dict(os.environ, RECALL_SEARCH_DAY_MODEL="heavy", RECALL_PAIRED_FIXTURE_DIR="x"):
            result, child = self.attempt(output())
        self.assertEqual(result["status"], "pass")
        self.assertEqual(result["base"]["mcp"]["ranks"], {"hit": 1})
        self.assertEqual(result["base"]["panel"]["negatives"], {"empty": True})
        env = child.call_args.args[1]
        self.assertEqual([k for k in env if k.startswith("RECALL_")], ["RECALL_SEARCH_DAY"])
        self.assertIn("tokens", result["skipped"])

    def test_successful_swift_is_not_a_score(self):
        for data in [output(hits=["b"]), output(hits=[]), output(empty=["a"]),
                     output(complete=False), output(ms=float("nan")), output(ms=True),
                     output().split("SEARCH_DAY mcp")[0], output() + "SEARCH_DAY mcp []",
                     output().replace('"ms":', '"ms":1,"ms":'), output(workday=row(excluded_hits=1)),
                     output().replace(runner.FAST[-1], "skipped"), output() + "SEARCH_MODEL x"]:
            with self.subTest(length=len(data)):
                result, _ = self.attempt("child-output\n" + data)
                self.assertEqual(result["status"], "fail")
        result, _ = self.attempt(output(hits=["b"]))
        self.assertTrue(result["base"]["panel"]["retrieval_pass"])
        self.assertFalse(result["base"]["mcp"]["retrieval_pass"])

    def test_invalid_score_or_failed_process_cannot_pass(self):
        with patch.object(runner.score_search_day, "paired", return_value={"retrieval_pass": "true"}):
            self.assertEqual(self.attempt(output())[0]["failure"], "base_score")
        self.assertEqual(self.attempt(output(), 1)[0]["failure"], "base_swift")

    def test_frozen_revision(self):
        self.snapshot.return_value = {"dirty": True}
        with patch.object(runner, "invoke") as child:
            self.assertEqual(runner.run(True)["failure"], "revision")
            child.assert_not_called()
        self.snapshot.side_effect = [{"revision": "a"}, {"revision": "b"}]
        self.assertEqual(self.attempt(output())[0]["failure"], "revision_changed")

    def test_full_requires_held_audio_and_token_evidence(self):
        import test_verify_audio_replay
        import test_check_mcp_cost

        replay = test_verify_audio_replay.PairedReplayTests()
        replay.setUp()
        base = output() + "".join(f"Test {name}() passed after 0.2s.\n" for name in runner.EXTRA)
        base = base.replace("timedHideReloadsAllExistingReaders()",
                            "timedHideReloadsAllExistingReaders(removedEarly:) with 2 test cases")
        base += "".join("REPLAY " + json.dumps(r) + "\n" for r in replay.rows.values())
        for prefix, counts in runner.SAMPLES.items():
            for size, count in counts.items():
                base += "".join(prefix + " " + json.dumps(dict(rows=size, nanos=i + 1)) + "\n"
                                for i in range(count))
        held = "\n".join(line for line in output().splitlines()
                         if line.startswith("SEARCH_DAY") or "syntheticSearchDay" in line)
        held = held.replace('"hit"', '"other"').replace('"empty"', '"control"')
        truth = dict(fixture("truth"), other=dict(target="a", split="held"),
                     control=dict(target=None, split="held"))
        def dist(n):
            return dict(low=n, median=n, p95=n, high=n)

        sessions = []
        for size in (8, 128, 2048):
            for mode in ("none", "json", "findings"):
                entry = test_check_mcp_cost.summary(size, mode)
                entry.update(session=dist(2000), instructions=0 if mode == "none" else 50,
                             incremental=dist(0 if mode == "none" else 1500),
                             hits=0 if mode == "none" else 6, briefing=40 if mode == "json" else 0)
                sessions.append(entry)
        metrics = dict(input=dist(30), output=dist(270), total=dist(300))
        previews = [dict(rows=n, group="stress" if n == 2075 else "quality", mode="default-json",
                         default=metrics, limit20=metrics, flags=[], hits=6, duplicates=0,
                         rounds=5, calls=5 * width,
                         within_budget=5 * width, success=width, cases=width)
                    for n, width in [(8, 5), (128, 5), (2048, 5), (2075, 3)]]

        def trial(first=base, second=held, tokens=previews):
            replies = [first, second, *("\n".join(map(json.dumps, group))
                                        for group in ([r for r in sessions if r["mode"] != "findings"],
                                                      [r for r in sessions if r["mode"] == "findings"], tokens))]
            with patch.object(runner, "invoke", side_effect=[(0, r.encode()) for r in replies]), patch.object(
                runner.score_search_day, "fixture", side_effect=lambda n: truth if n == "truth" else fixture(n)
            ):
                return runner.run(True)

        result = trial()
        self.assertEqual(result["status"], "pass")
        self.assertTrue(result["audio"]["control_rejected"])
        self.assertEqual(result["held"]["panel"]["ranks"], {"other": 1})
        self.assertEqual(trial(second=held.replace('["a"]', '["b"]'))["failure"], "score_failed")
        self.assertEqual(trial(first=base.replace("REPLAY ", "", 1))["failure"], "pcm_replay")
        self.assertEqual(trial(tokens=[])["failure"], "token_scores_or_cache")
        for partial in ("", " with 1 test case", " with 3 test cases"):
            self.assertEqual(trial(first=base.replace(" with 2 test cases", partial))["failure"],
                             "base_swift")

        for change in (dict(calls=0, within_budget=0), dict(group="stress"), dict(rounds=4),
                       dict(cases=0, success=0), dict(hits=0), dict(mode="json"), dict(calls=25.0),
                       dict(default=dict(metrics, output=dist(False))),
                       dict(default=dict(metrics, total={"high": 300}))):
            with self.subTest(change=change), self.assertRaises(ValueError):
                runner.validate_tokens(sessions, [dict(previews[0], **change), *previews[1:]])
        for change in (dict(instructions=0), dict(briefing=True), dict(session=dist(0))):
            with self.assertRaises(ValueError):
                runner.validate_tokens([sessions[0], dict(sessions[1], **change), *sessions[2:]], previews)

    def test_missing_and_extra_calls_even_with_valid_summary(self):
        for prefix, sizes in runner.SAMPLES.items():
            lines = [prefix + " " + json.dumps(dict(rows=size, nanos=i + 1))
                     for size, count in sizes.items() for i in range(count)]
            for bad in (lines[1:], lines + lines[:1], lines[1:] + lines[-1:]):
                with self.assertRaises(ValueError):
                    runner.samples("\n".join(bad), prefix)

    def test_manifest_contains_digest_only(self):
        manifest = self.real_snapshot(False)
        self.assertEqual(manifest["fixture_sha256"]["truth"],
                         hashlib.sha256(runner.KEY.read_bytes()).hexdigest())
        self.assertNotIn("target", json.dumps(manifest))

    @unittest.skipUnless(Path("/usr/bin/sandbox-exec").exists(), "macOS sandbox required")
    def test_child_can_open_requests_but_not_truth(self):
        code = """
from pathlib import Path
folder = Path("bench/search-day")
for name in ("requests", "held", "day"):
    (folder / (name + ".json")).open("rb").close()
for name, mode in (("truth", "rb"), ("requests", "r+b")):
    try:
        (folder / (name + ".json")).open(mode).close()
    except PermissionError:
        continue
    raise SystemExit(1)
"""
        status, _ = runner.invoke([sys.executable, "-IB", "-c", code], {}, 15)
        self.assertEqual(status, 0)

    @unittest.skipUnless(Path("/usr/bin/sandbox-exec").exists(), "macOS sandbox required")
    def test_checkout_in_temporary_storage_is_still_read_only_outside_build(self):
        with tempfile.TemporaryDirectory() as folder, patch.object(runner, "ROOT", Path(folder).resolve()):
            (runner.ROOT / ".build").mkdir()
            code = """
from pathlib import Path
Path(".build/result").write_text("ok")
try:
    Path("fixture").write_text("changed")
except PermissionError:
    raise SystemExit(0)
raise SystemExit(1)
"""
            status, _ = runner.invoke([sys.executable, "-IB", "-c", code], {}, 15)
            self.assertEqual(status, 0)
            self.assertFalse((runner.ROOT / "fixture").exists())

    def test_timeout_stops_group_without_emitting_child_text(self):
        with (
            patch.object(runner, "child_profile", return_value="test-profile"),
            patch.object(subprocess, "Popen") as launch,
            patch.object(os, "killpg") as kill,
        ):
            child = launch.return_value.__enter__.return_value
            child.pid = 123
            child.communicate.side_effect = subprocess.TimeoutExpired("child-output", 1800)
            result = runner.run(False)
            self.assertEqual(result["failure"], "base_swift_timeout")
            command = launch.call_args.args[0]
            self.assertEqual(command[:3], ["/usr/bin/sandbox-exec", "-p", "test-profile"])
            self.assertIn("--disable-sandbox", command[3:])
            self.assertTrue(launch.call_args.kwargs["start_new_session"])
            kill.assert_called_once_with(123, signal.SIGKILL)
            self.assertNotIn("child-output", json.dumps(result))


if __name__ == "__main__":
    unittest.main()
