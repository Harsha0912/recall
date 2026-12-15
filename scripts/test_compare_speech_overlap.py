from pathlib import Path
import random
import runpy
import tempfile
import unittest

lab = runpy.run_path(str(Path(__file__).with_name("compare_speech_overlap.py")))


class OverlapTest(unittest.TestCase):
    def setUp(self):
        rng = random.Random(65)
        self.local = tuple(rng.uniform(-0.1, 0.1) for _ in range(16000))
        self.remote = tuple(rng.uniform(-0.1, 0.1) for _ in range(16000))

    def test_no_reference_leaves_the_original_intact(self):
        for reference in (None, (0.0,) * len(self.local)):
            result, delay, gain = lab["estimate"](self.local, reference)
            self.assertIs(result, self.local)
            self.assertIsNone(delay)
            self.assertIsNone(gain)

    def test_known_delay_and_gain(self):
        signal = lab["lagged"](self.remote, 72)
        mixed = lab["mix"]((0.0,) * len(signal), signal, 0.45)
        output, delay, gain = lab["estimate"](mixed, self.remote)
        self.assertEqual((delay, gain), (72, 0.45))
        self.assertLess(max(map(abs, output)), 1e-10)

    def test_projection_can_destroy_wanted_signal(self):
        result = lab["compare"]("same_signal", lab["lagged"](self.remote, 72), self.remote, 0.45)
        self.assertEqual(result["fit_error"], 1.0)
        clean = lab["compare"]("unrelated_reference", self.local, self.remote, 0)
        self.assertEqual(clean["raw_error"], 0)
        self.assertGreater(clean["fit_error"], 0)

    def test_transcript_controls(self):
        mic = [(1, 90), (2, 100), (1, 151)]
        self.assertEqual(lab["deduplicate"](mic, []), [1, 2, 1])
        self.assertEqual(lab["deduplicate"](mic, [(1, 0)]), [2, 1])
        self.assertEqual(lab["token_control"]()["genuine_repeat_kept"], 0)
        self.assertEqual(lab["token_control"]()["echo_left"], 0)

    def test_unapproved_fixture_rejected_before_decode(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder).resolve() / "included.wav"
            path.write_bytes(b"wrong")
            with self.assertRaisesRegex(ValueError, "Unexpected synthetic"):
                lab["track"](path)


if __name__ == "__main__":
    unittest.main()
