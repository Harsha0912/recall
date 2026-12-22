#!/usr/bin/python3 -IB
import contextlib
import importlib.util
import io
import json
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


licenses = load("collect_licenses", ROOT / "scripts" / "collect-licenses.py")


class CollectLicenses(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.checkouts = self.root / "checkouts"
        self.write("LICENSE", "Recall's own text")
        self.write("scripts/licenses/speller/speller.txt", "speller text")
        self.write("scripts/licenses/speller/trie.txt", "trie text")
        self.write("checkouts/one/LICENSE.md", "one text")
        self.write("checkouts/one/NOTICE.txt", "one notice")
        self.write("checkouts/one/LicenseReader.swift", "not a license")
        self.write("checkouts/FluidAudio/LICENSE", "fluid text")
        self.write("checkouts/FluidAudio/ThirdPartyLicenses/cluster-LICENSE.md", "cluster text")
        self.write("checkouts/FluidAudio/ThirdPartyLicenses/KokoroANE-v3/NOTICE", "speech text")
        self.pins("https://example.org/a/one.git", "https://example.org/b/FluidAudio")

    def write(self, name, text):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
        return path

    def pins(self, *locations):
        pins = [
            {"identity": location.rsplit("/", 1)[-1].lower(), "location": location, "state": {"revision": "a" * 40, "version": "1.2.3"}}
            for location in locations
        ]
        self.write("Package.resolved", json.dumps({"pins": pins, "version": 3}))

    def run_script(self):
        out, errors = self.root / "Licenses.txt", io.StringIO()
        out.unlink(missing_ok=True)
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(errors):
            code = licenses.main(["--root", str(self.root), "--checkouts", str(self.checkouts), "--out", str(out)])
        return code, out.read_text() if out.exists() else None, errors.getvalue()

    def test_collects_every_package_and_the_parts_inside_them(self):
        code, text, _ = self.run_script()
        self.assertEqual(code, 0)
        self.assertTrue(text.startswith(licenses.HEADING + "\n"))
        for expected in ("Recall's own text", "one text", "one notice", "fluid text", "cluster text", "speller text",
                         "trie text", "- one 1.2.3", "- trie, part of speller", "https://example.org/a/one\n"):
            self.assertIn(expected, text)
        for left_out in ("not a license", "speech text", str(self.root)):
            self.assertNotIn(left_out, text)

    def test_stops_when_a_package_has_no_license(self):
        for change in (
            lambda: (self.checkouts / "one" / "LICENSE.md").unlink(),
            lambda: self.write("checkouts/one/LICENSE.md", " \n"),
            lambda: self.pins("https://example.org/a/one", "https://example.org/c/new"),
            lambda: self.pins(),
            lambda: self.write("Package.resolved", "{}"),
        ):
            self.setUp()
            change()
            code, text, error = self.run_script()
            self.assertEqual((code, text), (1, None))
            self.assertIn("error: could not collect the license notices", error)

    def test_the_release_check_and_this_step_agree(self):
        ship = load("distribute", ROOT / "scripts" / "distribute.py")
        self.assertEqual(ship.LICENSES_HEADING, licenses.HEADING + "\n")

    def test_the_left_out_parts_match_what_the_package_file_turns_on(self):
        package = " ".join((ROOT / "Package.swift").read_text().split())
        self.assertIn('FluidAudio.git", exact: "0.18.3", traits: ["Diarizer"] )', package)
        pins = {pin["identity"]: pin["state"]["version"] for pin in json.loads((ROOT / "Package.resolved").read_text())["pins"]}
        self.assertEqual((pins["fluidaudio"], pins["swift-sentencepiece"]), ("0.18.3", "0.0.6"))

    def test_the_parts_inside_the_word_splitter_are_all_here(self):
        names = {path.stem for path in (ROOT / "scripts" / "licenses" / "sentencepiece").glob("*.txt")}
        self.assertEqual(names, {"abseil", "darts-clone", "esaxx", "protobuf-lite", "sentencepiece"})


if __name__ == "__main__":
    unittest.main()
