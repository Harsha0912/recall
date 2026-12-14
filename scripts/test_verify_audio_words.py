import json
from pathlib import Path
import runpy
import subprocess
import sys
import unittest


SCRIPT = Path(__file__).with_name("verify_audio_words.py")
PHRASES = runpy.run_path(str(SCRIPT.parents[1] / "bench/voice_fixtures.py"))["PHRASES"]


class PairedWordsTests(unittest.TestCase):
    def setUp(self):
        self.pairs = {key: {"mic": PHRASES[key], "system": PHRASES["control"]}
                      for key in ("allowed", "included")}

    def check(self, status, raw=None):
        data = json.dumps(self.pairs).encode() if raw is None else raw
        result = subprocess.run([sys.executable, "-I", "-B", str(SCRIPT)], input=data,
                                capture_output=True, timeout=5)
        self.assertEqual(result.returncode, status)
        self.assertEqual(result.stderr, b"")
        report = json.loads(result.stdout)
        self.assertIs(report["pass"], status == 0)
        if status == 2:
            self.assertEqual(report, {"pass": False, "error": "invalid evidence"})
        for key in ("included", "allowed", "control", "private", "off"):
            for token in PHRASES[key].lower().replace(".", "").split():
                self.assertNotIn(token.encode(), result.stdout.lower())
        self.assertNotIn(b"unlisted", result.stdout.lower())
        return report

    def test_clean_in_either_trial_order(self):
        clean = self.check(0)
        self.pairs = dict(reversed(list(self.pairs.items())))
        self.assertEqual(self.check(0), clean)
        for row in clean["routes"].values():
            self.assertEqual((row["hits"], row["expected"]), (16, 16))
            self.assertTrue(row["pass"])

    def test_simulated_counts_only(self):
        self.pairs["included"]["mic"] = " ".join(
            PHRASES["included"].split()[:3] + PHRASES["control"].split()[:3])
        routes = self.check(1)["routes"]
        mic = routes["mic"]
        self.assertEqual((mic["hits"], mic["misses"], mic["wrong_route"], mic["insertions"]),
                         (11, 5, 3, 3))
        self.assertTrue(routes["system"]["pass"])

    def test_one_miss_cannot_be_averaged_across_routes(self):
        self.pairs["allowed"]["system"] = " ".join(PHRASES["control"].split()[1:])
        routes = self.check(1)["routes"]
        self.assertEqual(routes["system"]["hits"], 15)
        self.assertTrue(routes["mic"]["pass"])

    def test_order_matters_within_trial(self):
        tokens = PHRASES["allowed"].split()
        tokens[:2] = reversed(tokens[:2])
        self.pairs["allowed"]["mic"] = " ".join(tokens)
        row = self.check(1)["trials"]["allowed"]["mic"]
        self.assertEqual((row["hits"], row["insertions"], row["repeats"]), (7, 1, 0))

    def test_excess_words_and_canaries(self):
        self.pairs["allowed"]["system"] += " " + PHRASES["control"].split()[0] + " unlisted"
        self.pairs["included"]["system"] += " " + PHRASES["included"].split()[0]
        row = self.check(1)["routes"]["system"]
        self.assertEqual((row["repeats"], row["insertions"], row["wrong_route"]), (1, 3, 1))
        for key in ("private", "off"):
            self.pairs["allowed"]["mic"] = PHRASES["allowed"] + " " + PHRASES[key]
            self.assertEqual(self.check(1)["routes"]["mic"]["excluded"], 8)

    def test_independent_negative_controls(self):
        for key, count in (("private", "excluded"), ("off", "excluded"),
                           ("control", "wrong_route"), ("allowed", "repeats")):
            self.pairs["allowed"]["mic"] = PHRASES["allowed"] + " " + PHRASES[key].split()[0]
            row = self.check(1)["routes"]["mic"]
            self.assertEqual((row["hits"], row[count]), (16, 1))

    def test_strict_envelope(self):
        raw = json.dumps(self.pairs).encode()
        self.check(2, raw.replace(b'"mic":', b'"mic":"unlisted","mic":', 1))
        self.check(2, raw.replace(b'"allowed":', b'"allowed":{},"allowed":', 1))
        self.check(2, raw + b" " * 8192)
        self.check(2, raw + raw)
        self.pairs["included"]["extra"] = "unlisted"
        self.check(2)

    def test_missing_or_invalid(self):
        for data in (b"", b"unlisted", b"{}", b"[]", b"\xff", b"[" * 2000,
                     b'{"allowed":0,"allowed":1}', b" " * 8193):
            self.check(2, data)
        for bad in ("", " ", None, [], 42, "word " * 129, "unlisted\x00"):
            self.pairs["included"]["mic"] = bad
            self.check(2)
        del self.pairs["included"]["mic"]
        self.check(2)
        del self.pairs["included"]
        self.check(2)


if __name__ == "__main__":
    unittest.main()
