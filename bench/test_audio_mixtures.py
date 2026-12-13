import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import audio_mixtures as audio
import numpy as np


class AudioMixturesTests(unittest.TestCase):
    def test_absent_silent_or_unrelated_playback_preserves_speech(self):
        random = np.random.default_rng(3)
        speech = random.normal(size=audio.RATE)
        for reference in (None, speech * 0, random.normal(size=audio.RATE)):
            np.testing.assert_array_equal(audio.cancel(speech, reference), speech)
            np.testing.assert_array_equal(audio.multipath(speech, reference), speech)

    def test_recovers_local_signal_with_unseen_delays_and_gains(self):
        random = np.random.default_rng(7)
        playback = random.normal(size=audio.RATE)
        local = random.normal(size=audio.RATE) * 0.1
        for lag, gain in ((0, 0.8), (739, 0.3), (3100, -0.25)):
            mic = local + gain * audio.delayed(playback, lag)
            residual = audio.cancel(mic, playback) - local
            self.assertLess(np.linalg.norm(residual), 0.03 * np.linalg.norm(local))

    def test_multipath_preserves_quiet_near_signal_in_independent_rooms(self):
        random = np.random.default_rng(815)
        playback = random.normal(size=audio.RATE * 2)
        quiet = random.normal(size=len(playback)) * 0.015
        silence = np.zeros_like(playback)
        np.testing.assert_array_equal(audio.multipath(silence, playback), silence)
        for _ in range(3):
            lags = random.choice(audio.RATE // 5, 4, replace=False)
            gains = random.uniform(0.04, 0.32, len(lags))
            room = sum(gain * audio.delayed(playback, lag) for gain, lag in zip(gains, lags))
            single = audio.cancel(room + quiet, playback)
            output = audio.multipath(room + quiet, playback)
            self.assertGreater(np.linalg.norm(single - quiet), np.linalg.norm(quiet))
            self.assertLess(np.linalg.norm(output - quiet), 0.03 * np.linalg.norm(quiet))
            self.assertLess(np.linalg.norm(audio.multipath(room, playback)), 1e-8)

    def test_enhancement_attenuates_constant_tone_without_changing_duration(self):
        tone = np.sin(np.arange(audio.RATE) * np.pi / 16)
        output = audio.enhance(tone)
        self.assertEqual(len(output), len(tone))
        self.assertLess(np.linalg.norm(output), 0.2 * np.linalg.norm(tone))

    def test_scorer_separates_unwanted_words_and_duplicate_phrases(self):
        rows = [
            dict(case="call", channel="mic", variant="baseline", target="", key="a"),
            dict(case="call", channel="direct", variant="baseline", target="included", key="b"),
            dict(case="clean", channel="mic", variant="baseline", target="control", key="c"),
        ]
        results = {"a": {"text": "Saffron canyon. Saffron canyon!"},
                   "b": {"text": audio.PHRASES["included"]},
                   "c": {"text": "Cobalt ribbon extra oboe."}}
        mic, direct, clean = audio.score(rows, results)
        self.assertEqual((mic["false_words"], mic["wanted_words"], mic["duplicate_hits"]), (4, 0, 1))
        self.assertEqual((direct["retained_words"], direct["false_words"]), (8, 0))
        self.assertEqual((clean["retained_words"], clean["false_words"]), (3, 1))
        self.assertNotIn("duplicate_hits", clean)
        self.assertNotIn("Saffron", json.dumps([mic, direct, clean]))
        self.assertEqual(audio.matches(["a", "b"], ["b", "a"]), 1)
        self.assertEqual(audio.matches(["a"], ["a", "a"]), 1)
        self.assertEqual(audio.matches(["a"], []), 0)
        with self.assertRaises(KeyError):
            audio.score(rows, {})

    def test_scores_do_not_expose_arbitrary_metadata(self):
        rows = [dict(case="clean", channel="mic", variant="baseline", target="control",
                     key="voice", folder="private", seconds=5.32, filter_cpu_ms=0.12)]
        output = {"voice": dict(text="private", asr_notes="private", asr_cpu_ms=10)}
        result, = audio.score(rows, output)
        self.assertNotIn("private", json.dumps(result))
        self.assertEqual(result["seconds"], 5.32)
        self.assertEqual(result["asr_cpu_ms"], 10)
        self.assertEqual(result["filter_cpu_ms"], 0.12)

    def test_local_engine_contract_resume_and_limit(self):
        def fake_run(args, **kwargs):
            self.assertIn("--local-model-dir", args)
            self.assertNotIn("--model-dir", args)
            self.assertTrue(kwargs["check"])
            args[-1].write_text('{"text": ""}')

        with tempfile.TemporaryDirectory() as scratch, patch.object(audio.subprocess, "run", side_effect=fake_run) as run:
            folder = Path(scratch)
            (folder / "output.json").write_text("untouched")
            rows = [{"key": key} for key in ["a", "a", "b"]]
            for step in (1, 2, 2):
                audio.transcribe(folder, rows, folder / "local", folder, "v2", 1)
                self.assertEqual(run.call_count, step)
            self.assertEqual((folder / "output.json").read_text(), "untouched")
            self.assertIn("asr_cpu_ms", json.loads((folder / "b.json").read_text()))
            with self.assertRaises(ValueError):
                audio.transcribe(folder, rows, folder / "local", folder, "v3", 1)


if __name__ == "__main__":
    unittest.main()
