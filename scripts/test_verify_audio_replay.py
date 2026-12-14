from contextlib import redirect_stdout
import io
import json
from pathlib import Path
import runpy
import unittest
from unittest.mock import patch

replay = runpy.run_path(str(Path(__file__).with_name("verify_audio_replay.py")))
summarize = replay["summarize"]
compare = replay["compare"]


class PairedReplayTests(unittest.TestCase):
    def setUp(self):
        self.rows = {}
        for trial in replay["TRIALS"]:
            for route, first in (("mic", 0), ("system", 4)):
                slots = list(range(first, first + 4))
                if trial == "broken" and route == "mic":
                    slots[1] = 5
                if trial == "music":
                    slots = [8, 9, 10, 11] if route == "system" else []
                if trial in ("silence", "ambient"):
                    slots = []
                self.rows[trial, route] = dict(
                    fixture="signal-markers", scenario=trial, route=route, slots=slots, digest="sample", unmatched=0,
                    samples=len(slots) * 16000, firstMS=0 if slots else None, excluded=0,
                )
                if trial == "leaked":
                    self.rows[trial, route].update(slots=[], samples=32000, unmatched=32000, excluded=32000)

    def test_order_and_duplicates_do_not_receive_extra_credit(self):
        row = self.rows["paired", "mic"]
        for slots, retained, duplicates, wrong in [
            ([3, 2, 1, 0], 1, 0, 0), ([0, 1, 1, 3], 3, 1, 0),
            ([0, 1, 2, 3, 3], 4, 1, 0), ([0, 1, 2, 5], 3, 0, 1)
        ]:
            row["slots"] = slots
            report = summarize(self.rows.values())
            self.assertFalse(report["pass"])
            case = report["cases"]["paired.mic"]
            self.assertEqual((case["retained"], case["duplicates"], case["wrong_route"]),
                             (retained, duplicates, wrong))

    def test_bad_control_must_be_seen_and_rejected(self):
        self.assertTrue(summarize(self.rows.values())["pass"])
        self.assertFalse(summarize(self.rows.values(), negative_control=True)["pass"])
        self.rows["leaked", "system"]["excluded"] = 31999
        self.assertFalse(summarize(self.rows.values())["pass"])
        self.rows["leaked", "system"]["excluded"] = 32000
        for slots in ([], [0, 1, 2, 3], [0, 1, 3, 2]):
            self.rows["broken", "mic"]["slots"] = slots
            self.assertFalse(summarize(self.rows.values())["pass"])

    def test_exclusion_and_recovery_are_separate_gates(self):
        row = self.rows["exclusion", "system"]
        for key, value in (("excluded", 1), ("unmatched", 1), ("firstMS", 1001),
                           ("firstMS", -1), ("firstMS", None), ("samples", 63999)):
            before = row[key]
            row[key] = value
            self.assertFalse(summarize(self.rows.values())["pass"])
            row[key] = before

    def test_quiet_music_and_broken_trials_cannot_hide_extras(self):
        for key in (("ambient", "mic"), ("silence", "system"), ("music", "mic"), ("broken", "mic")):
            row = self.rows[key]
            row["samples"] += 1
            self.assertFalse(summarize(self.rows.values())["pass"])
            row["samples"] -= 1

    def test_partial_or_repeated_results_never_pass(self):
        rows = list(self.rows.values())
        for altered in ([], rows[:-1], rows + rows[:1]):
            with self.assertRaises(ValueError):
                summarize(altered)

    def test_command_requires_evidence_and_negative_mode_exits_one(self):
        output = b"".join(b"REPLAY " + json.dumps(r).encode() + b"\n" for r in self.rows.values())
        for flags, raw, code in [([], output, 0), (["--negative-control"], output, 1), ([], b"", 2)]:
            stdout = io.StringIO()
            with patch("sys.argv", ["verify_audio_replay.py"] + flags), redirect_stdout(stdout), \
                    patch("subprocess.check_output", return_value=b"1234"), patch("subprocess.Popen") as popen:
                process = popen.return_value.__enter__.return_value
                process.returncode = 0
                process.communicate.return_value = (b"ignored private chatter\n" + raw, None)
                self.assertEqual(replay["main"](), code)
            self.assertNotIn("chatter", stdout.getvalue())
            self.assertEqual(json.loads(stdout.getvalue())["pass"], code == 0)

    def test_explicit_reference_mode_cannot_fall_back_to_markers(self):
        with self.assertRaises(ValueError):
            summarize(self.rows.values(), fixture="elevenlabs-reference-slots")
        before = dict(summarize(self.rows.values()), elapsed_s=20)
        for row in self.rows.values():
            row["fixture"] = "elevenlabs-reference-slots"
        after = dict(summarize(self.rows.values(), fixture="elevenlabs-reference-slots"), elapsed_s=20)
        with self.assertRaises(ValueError):
            compare(after, before)
        with self.assertRaises(ValueError):
            replay["run"](False, Path("relative"))

    def test_compare_only_matching_tracks(self):
        before = dict(summarize(self.rows.values()), elapsed_s=20)
        self.rows["restart", "system"]["firstMS"] = 50
        after = dict(summarize(self.rows.values()), elapsed_s=12)
        self.assertEqual(compare(after, json.loads(json.dumps(before))),
                         {"elapsed_s": -8, "restart.system": {"first_retained_ms": 50}})
        after["cases"]["exclusion.mic"]["first_retained_ms"] = None
        self.assertEqual(compare(after, before)["exclusion.mic"], {"first_retained_ms": [0, None]})
        before["inputs"] = "different"
        with self.assertRaises(ValueError):
            compare(after, before)


if __name__ == "__main__":
    unittest.main()
