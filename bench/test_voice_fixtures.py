import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

import voice_fixtures as fixtures


class VoiceFixturesTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.folder = Path(temp.name)
        self.pcm = b"\x80\x20" * fixtures.RATE

    def test_reuses_fixtures_without_credentials_or_network(self):
        for name in fixtures.PHRASES:
            fixtures.save(self.folder / f"{name}.wav", self.pcm)
        with patch.dict(os.environ, {}, clear=True), patch.dict("sys.modules", {"elevenlabs": None}):
            fixtures.generate(self.folder, "test-voice")
        self.assertEqual(fixtures.read(self.folder / "ten-minutes.wav"), self.pcm * 600)

    def test_only_requests_missing_fixed_text(self):
        for name in fixtures.PHRASES.keys() - {"control"}:
            fixtures.save(self.folder / f"{name}.wav", self.pcm)
        sdk = Mock()
        with patch.dict(os.environ, ELEVENLABS_API_KEY="synthetic"), patch.dict("sys.modules", {"elevenlabs": sdk}):
            client = sdk.ElevenLabs.return_value
            quota = client.user.subscription.get.return_value
            quota.character_limit, quota.character_count = 200, 200
            with self.assertRaises(SystemExit):
                fixtures.generate(self.folder, "test-voice")
            client.text_to_speech.convert.assert_not_called()
            quota.character_count = 0
            client.text_to_speech.convert.return_value = [self.pcm]
            fixtures.generate(self.folder, "test-voice")
            client.text_to_speech.convert.assert_called_once()
            kwargs = client.text_to_speech.convert.call_args.kwargs
            self.assertEqual(kwargs["voice_id"], "test-voice")
            self.assertEqual(kwargs["text"], fixtures.PHRASES["control"])
            self.assertEqual(kwargs["output_format"], "pcm_16000")

    def test_preview_only_prints_relative_cache_directory(self):
        with patch("sys.argv", ["voice_fixtures.py", "--voice-id", "preview"]), patch("builtins.print") as output:
            with patch.object(fixtures, "generate") as generate:
                fixtures.main()
                generate.assert_not_called()
            output.assert_called_once_with(fixtures.folder("preview").relative_to(fixtures.ROOT))

    def test_cache_separates_voices(self):
        self.assertNotEqual(fixtures.folder("first"), fixtures.folder("second"))

    def test_invalid_samples_never_replace_cached_audio(self):
        path = self.folder / "control.wav"
        fixtures.save(path, self.pcm)
        for sample in [b"", self.pcm + b"\0", bytes(len(self.pcm))]:
            with self.assertRaises(ValueError):
                fixtures.save(path, sample)
            self.assertEqual(fixtures.read(path), self.pcm)


if __name__ == "__main__":
    unittest.main()
