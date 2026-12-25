import base64
import contextlib
import hashlib
import io
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import distribute as ship


REVISION = "a" * 40
FEED_KEY = "AQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHyA="
TEAM = "ABCDE12345"
LEAF = b"synthetic leaf certificate"
IDENTITY = hashlib.sha1(LEAF).hexdigest().upper()
MARK = b"\nSYNTHETIC-SIGNATURE\n"
MIC = {ship.MICROPHONE: True}


def encode(version):
    major, minor = version
    return (major << 16) | (minor << 8)


def path_command(kind, text, start):
    data = text.encode() + b"\0"
    length = (start + len(data) + 7) // 8 * 8
    return struct.pack("<III", kind, length, start).ljust(start, b"\0") + data.ljust(length - start, b"\0")


def thin(cpu=0x0100000C, minos=(14, 0), platform=1, platforms=None, libraries=(), folders=(), kind=0xC):
    commands = [struct.pack("<IIIIII", ship.LC_BUILD_VERSION, 24, number, encode(minos), encode((26, 0)), 0)
                for number in platforms or (platform,)]
    commands += [path_command(kind, text, 24) for text in libraries]
    commands += [path_command(ship.LC_RPATH, text, 12) for text in folders]
    body = b"".join(commands)
    return struct.pack("<IIIIIIII", 0xFEEDFACF, cpu, 0, 2, len(commands), len(body), 0, 0) + body


def fat(*slices):
    header = struct.pack(">II", 0xCAFEBABE, len(slices))
    offset = 4096
    entries, body = b"", b""
    for cpu, data in slices:
        entries += struct.pack(">iiIII", cpu, 0, offset + len(body), len(data), 12)
        body += data + b"\0" * (4096 - len(data) % 4096)
    return (header + entries).ljust(offset, b"\0") + body


def requirement(identifier):
    return f'identifier "{identifier}" and anchor apple generic and certificate leaf[subject.OU] = {TEAM}'


def state(identifier, entitlements=None, authority="developer", team=TEAM, flags=0x10000, timestamp=False):
    return {"identifier": identifier, "team": team, "authority": authority, "flags": flags,
            "timestamp": timestamp, "requirement": requirement(identifier), "entitlements": entitlements or {}}


def write_signed_file(path, body, sig):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(body + MARK + json.dumps(sig, sort_keys=True).encode())
    path.chmod(0o755)


def plist(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "wb") as stream:
        plistlib.dump(data, stream)


def framework(root, name, version, sig, extra=None):
    fw = root / f"{name}.framework"
    versions = fw / "Versions" / version
    (versions / name).parent.mkdir(parents=True, exist_ok=True)
    (versions / name).write_bytes(thin())
    plist(versions / "Resources" / "Info.plist", {"CFBundleExecutable": name, "CFBundleIdentifier": f"org.example.{name}"})
    os.symlink(version, fw / "Versions" / "Current")
    os.symlink(f"Versions/Current/{name}", fw / name)
    os.symlink("Versions/Current/Resources", fw / "Resources")
    for item in extra or ():
        item(versions)
    (fw / ".signature.json").write_text(json.dumps(sig, sort_keys=True))
    return fw


def make_app(root, info=None, cli=None, sqlcipher=None, sparkle=True, app_state=None, cli_body=None, autoupdate_body=None):
    app = root / "Recall.app"
    contents = app / "Contents"
    data = {
        "CFBundleIdentifier": ship.BUNDLE_ID, "CFBundleExecutable": ship.EXECUTABLE, "CFBundleName": "Recall",
        "CFBundleShortVersionString": "0.2.0", "CFBundleVersion": "0.2.0", "LSMinimumSystemVersion": "14.0",
        "RecallRevision": REVISION, "RecallSchemaVersion": 10,
    }
    if sparkle:
        data.update(SUFeedURL="https://updates.example.invalid/appcast.xml", SUPublicEDKey=FEED_KEY,
                    SUVerifyUpdateBeforeExtraction=True, SURequireSignedFeed=True, SUSignedFeedFailureExpirationInterval=0,
                    SUEnableAutomaticChecks=False, SUAutomaticallyUpdate=False, SUAllowsAutomaticUpdates=True)
    data.update(info or {})
    for key in [k for k, v in data.items() if v is None]:
        del data[key]
    plist(contents / "Info.plist", data)
    (contents / "MacOS").mkdir(parents=True)
    (contents / "MacOS" / ship.EXECUTABLE).write_bytes(thin())
    (contents / "MacOS" / ship.EXECUTABLE).chmod(0o755)
    write_signed_file(contents / "MacOS" / ship.CLI, cli_body or thin(), cli or state(ship.BUNDLE_ID, MIC))
    frameworks = contents / "Frameworks"
    frameworks.mkdir()
    framework(frameworks, "SQLCipher", "A", sqlcipher or state("net.zetetic.SQLCipher"))
    if sparkle:
        def autoupdate(versions):
            write_signed_file(versions / "Autoupdate", autoupdate_body or thin(), state("org.sparkle-project.Sparkle.Autoupdate"))

        def updater(versions):
            helper = versions / "Updater.app"
            plist(helper / "Contents" / "Info.plist", {"CFBundleExecutable": "Updater"})
            (helper / "Contents" / "MacOS").mkdir(parents=True)
            (helper / "Contents" / "MacOS" / "Updater").write_bytes(thin())
            (helper / ".signature.json").write_text(json.dumps(state("org.sparkle-project.Sparkle.Updater"), sort_keys=True))

        framework(frameworks, "Sparkle", "B", state("org.sparkle-project.Sparkle"), [autoupdate, updater])
    resources = contents / "Resources" / "Recall_RecallServer.bundle"
    plist(resources / "Contents" / "Info.plist", {"CFBundleIdentifier": "Recall.RecallServer.resources"})
    (resources / "Contents" / "Resources").mkdir(parents=True)
    (resources / "Contents" / "Resources" / "index.html").write_text("<!doctype html>")
    (contents / "Resources" / "Licenses.txt").write_text(ship.LICENSES_HEADING + "\nmade-up notices\n")
    (app / ".signature.json").write_text(json.dumps(app_state or state(ship.BUNDLE_ID, MIC), sort_keys=True))
    return app


def done(code=0, out="", err=""):
    return subprocess.CompletedProcess([], code, out, err)


class FakeTools(ship.Tools):
    def __init__(self, home, store):
        super().__init__(home)
        self.store = store
        self.calls = []
        self.notary = {"app": "Accepted", "dmg": "Accepted"}
        self.accepted = set()
        self.change_requirement = False
        self.count = 0
        self.picture = b"II*\0 made-up picture"

    def run(self, argv):
        argv = [str(a) for a in argv]
        self.calls.append(argv)
        tool = Path(argv[0]).name
        return getattr(self, tool)(argv[1:])

    def sig_path(self, path):
        path = Path(path)
        return path / ".signature.json" if path.is_dir() else path

    def read_sig(self, path):
        path = Path(path)
        if path.suffix == ".dmg":
            return json.loads(path.read_text()).get("sig")
        target = self.sig_path(path)
        if path.is_dir():
            return json.loads(target.read_text()) if target.is_file() else None
        raw = target.read_bytes()
        at = raw.rfind(MARK)
        return json.loads(raw[at + len(MARK):]) if at >= 0 else None

    def write_sig(self, path, sig):
        path = Path(path)
        if path.suffix == ".dmg":
            data = json.loads(path.read_text())
            data["sig"] = sig
            path.write_text(json.dumps(data, sort_keys=True))
        elif path.is_dir():
            (path / ".signature.json").write_text(json.dumps(sig, sort_keys=True))
        else:
            raw = path.read_bytes()
            at = raw.rfind(MARK)
            write_signed_file(path, raw[:at] if at >= 0 else raw, sig)

    def ticket(self, path):
        path = Path(path)
        if path.suffix == ".dmg":
            return json.loads(path.read_text()).get("ticket", False)
        return (path / ".ticket").is_file()

    def codesign(self, args):
        path = args[-1]
        if args[0] == "-dvvv":
            sig = self.read_sig(path)
            if sig is None:
                return done(1, err=f"{path}: code object is not signed at all\n")
            names = {"developer": ["Developer ID Application: Example Maker (%s)" % TEAM, *ship.CHAIN],
                     "development": ["Apple Development: Example Maker (%s)" % TEAM, "Apple Worldwide Developer Relations Certification Authority", "Apple Root CA"],
                     "adhoc": []}[sig["authority"]]
            flag_names = "runtime" if sig["flags"] & 0x10000 else "none"
            lines = [f"Executable={path}", f"Identifier={sig['identifier']}",
                     f"CodeDirectory v=20500 size=100 flags=0x{sig['flags']:x}({flag_names}) hashes=1+0 location=embedded",
                     "CDHash=" + hashlib.sha1(json.dumps(sig, sort_keys=True).encode()).hexdigest()]
            lines += [f"Authority={n}" for n in names]
            if sig["authority"] == "adhoc":
                lines.append("Signature=adhoc")
            lines.append("Timestamp=18 Dec 2026 at 22:00:00" if sig["timestamp"] else "Signed Time=18 Dec 2026 at 22:00:00")
            lines.append("TeamIdentifier=" + (sig["team"] if sig["authority"] != "adhoc" else "not set"))
            return done(0, out=f"designated => {sig['requirement']}\n", err="\n".join(lines) + "\n")
        if args[:3] == ["-d", "--entitlements", "-"]:
            sig = self.read_sig(path)
            return done(0, out=plistlib.dumps(sig["entitlements"]).decode() if sig and sig["entitlements"] else "")
        if args[0] == "-d" and args[1].startswith("--extract-certificates="):
            prefix = args[1].split("=", 1)[1]
            for n, blob in enumerate((LEAF, b"ca", b"root")):
                Path(f"{prefix}{n}").write_bytes(blob)
            return done()
        if args[0] == "--verify":
            sig = self.read_sig(path)
            if sig is None:
                return done(1, err="not signed")
            if "--check-notarization" in args and not self.ticket(path):
                return done(3, err="not notarized")
            return done()
        if args[0] == "--force":
            identity = args[args.index("--sign") + 1]
            old = self.read_sig(path) or {}
            preserve = ship.PRESERVE in args
            sig = {"identifier": old.get("identifier") if preserve else Path(path).stem,
                   "team": TEAM, "authority": "developer" if identity == IDENTITY else "development",
                   "flags": (old.get("flags", 0) if preserve else 0) | (0x10000 if "runtime" in args else 0),
                   "timestamp": "--timestamp" in args,
                   "requirement": old.get("requirement") if preserve else requirement(Path(path).stem),
                   "entitlements": old.get("entitlements", {}) if preserve else {}}
            if self.change_requirement and Path(path).name == "recall":
                sig["requirement"] += " and true"
            self.write_sig(path, sig)
            return done()
        raise AssertionError(args)

    def snapshot(self, source):
        self.count += 1
        target = self.store / str(self.count)
        shutil.copytree(source, target, symlinks=True)
        return target

    def ditto(self, args):
        if args[:2] == ["-c", "-k"]:
            source, archive = Path(args[-2]), Path(args[-1])
            holder = self.store / f"zip-{self.count + 1}"
            holder.mkdir()
            shutil.copytree(source, holder / source.name, symlinks=True)
            self.count += 1
            archive.write_text(json.dumps({"snapshot": str(holder), "digest": ship.tree_digest(holder)}))
            return done()
        if args[:2] == ["-x", "-k"]:
            data = json.loads(Path(args[2]).read_text())
            for item in Path(data["snapshot"]).iterdir():
                shutil.copytree(item, Path(args[3]) / item.name, symlinks=True)
            return done()
        if args[:4] == list(ship.COPY):
            shutil.copytree(args[4], args[5], symlinks=True)
            return done()
        raise AssertionError(args)

    def xcrun(self, args):
        if args[0] == "swift":
            Path(args[2]).write_bytes(self.picture)
            return done()
        if args[:2] == ["notarytool", "submit"]:
            label = "dmg" if args[2].endswith(".dmg") else "app"
            status = self.notary[label]
            if status == "Accepted":
                self.accepted.add(label)
            return done(0, out=json.dumps({"id": "2f8d2a44-1c1b-4d7b-9a3c-%012d" % len(self.calls), "status": status, "message": "done"}))
        if args[:2] == ["notarytool", "log"]:
            Path(args[-1]).write_text(json.dumps({"issues": None, "status": "Accepted"}))
            return done()
        if args[:2] == ["stapler", "staple"]:
            path = Path(args[-1])
            label = "dmg" if path.suffix == ".dmg" else "app"
            if label not in self.accepted:
                return done(65, err="Could not find a ticket")
            if path.suffix == ".dmg":
                data = json.loads(path.read_text())
                data["ticket"] = True
                path.write_text(json.dumps(data, sort_keys=True))
            else:
                (path / ".ticket").write_text("ticket")
            return done()
        if args[:2] == ["stapler", "validate"]:
            return done() if self.ticket(args[-1]) else done(65, err="does not have a ticket stapled to it")
        raise AssertionError(args)

    def hdiutil(self, args):
        if args[0] == "create":
            source = self.snapshot(args[args.index("-srcfolder") + 1])
            Path(args[-1]).write_text(json.dumps({"snapshot": str(source), "sig": None, "ticket": False}, sort_keys=True))
            return done()
        if args[0] == "verify":
            return done()
        if args[0] == "attach":
            mount = Path(args[args.index("-mountpoint") + 1])
            data = json.loads(Path(args[-1]).read_text())
            for item in Path(data["snapshot"]).iterdir():
                if item.is_symlink():
                    os.symlink(os.readlink(item), mount / item.name)
                elif item.is_file():
                    shutil.copyfile(item, mount / item.name)
                else:
                    shutil.copytree(item, mount / item.name, symlinks=True)
            return done()
        if args[0] == "detach":
            for item in Path(args[-1]).iterdir():
                if item.is_symlink() or item.is_file():
                    item.unlink()
                else:
                    shutil.rmtree(item)
            return done()
        raise AssertionError(args)

    def spctl(self, args):
        path = args[-1]
        sig = self.read_sig(path)
        if sig and sig["authority"] == "developer" and sig["timestamp"] and self.ticket(path):
            return done(0, err=f"{path}: accepted\nsource=Notarized Developer ID\norigin=Developer ID Application: Example Maker ({TEAM})\n")
        return done(3, err=f"{path}: rejected\n")


class Base(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(os.path.realpath(temp.name))
        self.home = self.root / "home"
        self.home.mkdir()
        (self.root / "store").mkdir()
        (self.root / "tmp").mkdir()
        previous = tempfile.tempdir
        tempfile.tempdir = str(self.root / "tmp")
        self.addCleanup(setattr, tempfile, "tempdir", previous)
        (self.root / "build").mkdir()
        self.tools = FakeTools(self.home, self.root / "store")

    def app(self, **kwargs):
        return make_app(self.root / "build", **kwargs)

    def main(self, *argv, practice=True):
        if practice and argv[0] == "release":
            argv += ("--practice",)
        err, out = io.StringIO(), io.StringIO()
        with contextlib.redirect_stderr(err), contextlib.redirect_stdout(out):
            code = ship.main(list(argv), self.tools)
        return code, out.getvalue(), err.getvalue()

    def refused(self, guard, *argv):
        code, _, err = self.main(*argv)
        self.assertEqual(code, 1, err)
        self.assertIn(f"error: {guard}:", err)
        return err

    def release(self, app, out, *extra):
        sequence = () if "--previous" in extra else ("--first-release",)
        return self.main("release", "--app", str(app), "--revision", REVISION, "--notary-profile", "recall-notary",
                         "--out", str(out), "--resign", *sequence, *extra)


class MachO(Base):
    def write(self, name, data):
        path = self.root / name
        path.write_bytes(data)
        return path

    def test_reads_thin_and_universal_slices(self):
        sample = thin(libraries=["@rpath/libswiftSample.dylib"], folders=["/usr/lib/swift"])
        self.assertEqual(ship.macho_slices(self.write("a", sample)), [
            {"arch": "arm64", "platform": 1, "minos": (14, 0, 0, 0),
             "libraries": ["@rpath/libswiftSample.dylib"], "folders": ["/usr/lib/swift"]}])
        both = ship.macho_slices(self.write("b", fat((0x01000007, thin(0x01000007, (13, 0))), (0x0100000C, thin(minos=(15, 2))))))
        self.assertEqual([(s["arch"], s["minos"]) for s in both], [("x86_64", (13, 0, 0, 0)), ("arm64", (15, 2, 0, 0))])

    def test_ignores_other_files_and_refuses_malformed_headers(self):
        self.assertIsNone(ship.macho_slices(self.write("text", b"#!/bin/sh\necho hi\n")))
        self.assertIsNone(ship.macho_slices(self.write("class", struct.pack(">II", 0xCAFEBABE, 52))))
        broken = thin()[:32] + struct.pack("<II", ship.LC_BUILD_VERSION, 4)
        with self.assertRaises(ship.Refusal):
            ship.macho_slices(self.write("broken", broken))

    def test_inventory_signs_nested_code_before_its_container(self):
        app = self.app()
        _, items = ship.inventory(app)
        rel = [str(p.relative_to(os.path.realpath(app))) for p in items]
        self.assertEqual(rel, [
            "Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate",
            "Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app",
            "Contents/Frameworks/SQLCipher.framework",
            "Contents/Frameworks/Sparkle.framework",
            "Contents/MacOS/recall",
            ".",
        ])


class Preflight(Base):
    def check(self, app, *extra):
        return self.main("preflight", "--app", str(app), "--revision", REVISION, *extra)

    def test_accepts_a_developer_id_build(self):
        code, out, err = self.check(self.app())
        self.assertEqual(code, 0, err)
        self.assertIn("6 signed items", out)
        self.assertIn("arm64", out)

    def test_refuses_untrusted_signatures(self):
        for case, kwargs in {
            "adhoc": dict(sqlcipher=state("net.zetetic.SQLCipher", authority="adhoc")),
            "development": dict(app_state=state(ship.BUNDLE_ID, MIC, authority="development")),
            "team": dict(cli=state(ship.BUNDLE_ID, MIC, team="ZZZZZ99999")),
            "runtime": dict(cli=state(ship.BUNDLE_ID, MIC, flags=0)),
            "debuggable": dict(cli=state(ship.BUNDLE_ID, {**MIC, "com.apple.security.get-task-allow": True})),
            "microphone": dict(app_state=state(ship.BUNDLE_ID)),
        }.items():
            with self.subTest(case):
                shutil.rmtree(self.root / "build" / "Recall.app", ignore_errors=True)
                code, _, err = self.check(self.app(**kwargs))
                self.assertEqual(code, 1)
                self.assertTrue(err.startswith("error: "), err)

    def test_refuses_builds_that_are_not_public(self):
        for guard, info in (
            ("verification-build", {"RecallVerificationOnly": True}),
            ("update-channel", {"RecallUpdateChannel": "personal"}),
            ("revision", {"RecallRevision": "b" * 40}),
            ("revision", {"RecallRevision": None}),
            ("schema", {"RecallSchemaVersion": None}),
            ("schema", {"RecallSchemaVersion": 9}),
            ("schema", {"RecallSchemaVersion": 11}),
            ("schema", {"RecallSchemaVersion": True}),
            ("minimum-os", {"LSMinimumSystemVersion": "13.5"}),
            ("drive-client", {"RecallGoogleClientID": "id", "RecallGoogleClientSecret": "secret"}),
            ("updates", {"SUEnableAutomaticChecks": True}),
            ("updates", {"SUAutomaticallyUpdate": True}),
            ("updates", {"SURequireSignedFeed": None}),
            ("updates", {"SUFeedURL": "http://updates.example.invalid/appcast.xml"}),
            ("updates", {"SUFeedURL": "https://reader:secret@updates.example.invalid/appcast.xml"}),
            ("updates", {"SUFeedURL": "https:///appcast.xml"}),
            ("updates", {"SUFeedURL": "https://[updates.example.invalid/appcast.xml"}),
            ("updates", {"SUPublicEDKey": "A" * 43 + "="}),
            ("updates", {"SUPublicEDKey": FEED_KEY[:-4] + "="}),
            ("updates", {"SUPublicEDKey": FEED_KEY.rstrip("=")}),
            ("updates", {"SUPublicEDKey": FEED_KEY[:-2] + "B="}),
            ("updates", {"SUPublicEDKey": "not a key"}),
            ("updates", {"SUSignedFeedFailureExpirationInterval": None}),
            ("updates", {"SUSignedFeedFailureExpirationInterval": 1728000}),
            ("updates", {"SUSignedFeedFailureExpirationInterval": -1}),
            ("updates", {"SUSignedFeedFailureExpirationInterval": False}),
            ("updates", {"SUSignedFeedFailureExpirationInterval": "0"}),
            ("updates", {"SUEnableAutomaticChecks": None}),
            ("updates", {"SUEnableAutomaticChecks": "NO"}),
            ("updates", {"SUAutomaticallyUpdate": None}),
            ("updates", {"SUAutomaticallyUpdate": 0}),
            ("updates", {"SUEnableJavaScript": "YES"}),
            ("updates", {"SUEnableJavaScript": True}),
        ):
            with self.subTest(guard=guard, info=info):
                shutil.rmtree(self.root / "build" / "Recall.app", ignore_errors=True)
                self.refused(guard, "preflight", "--app", str(self.app(info=info)), "--revision", REVISION)

    def test_refuses_an_app_without_license_notices(self):
        for number, text in enumerate((None, "", "something else\n")):
            app = make_app(self.root / f"licenses-{number}")
            path = app / "Contents" / "Resources" / "Licenses.txt"
            path.unlink()
            if text is not None:
                path.write_text(text)
            self.refused("licenses", "preflight", "--app", str(app), "--revision", REVISION)

    def test_accepts_a_real_zero_expiry(self):
        code, _, err = self.check(self.app(info={"SUSignedFeedFailureExpirationInterval": 0.0}))
        self.assertEqual(code, 0, err)

    def test_refuses_a_build_without_the_update_feed(self):
        err = self.refused("updates", "preflight", "--app", str(self.app(sparkle=False)), "--revision", REVISION)
        self.assertIn("RECALL_SHIPPING=1", err)

    def test_drive_client_needs_an_explicit_choice(self):
        app = self.app(info={"RecallGoogleClientID": "id", "RecallGoogleClientSecret": "secret"})
        code, _, err = self.check(app, "--publish-drive-client")
        self.assertEqual(code, 0, err)

    def test_refuses_half_a_google_client(self):
        whole = {"RecallGoogleClientID": "id", "RecallGoogleClientSecret": "secret"}
        for key in whole:
            for damaged in (None, "", " ", "se cret", 7):
                with self.subTest(key=key, damaged=damaged):
                    shutil.rmtree(self.root / "build" / "Recall.app", ignore_errors=True)
                    app = self.app(info={name: value for name, value in {**whole, key: damaged}.items() if value is not None})
                    code, _, err = self.check(app, "--publish-drive-client")
                    self.assertEqual(code, 1)
                    self.assertIn("damaged or incomplete Google client", err)

    def test_refuses_code_that_cannot_run_on_every_supported_mac(self):
        for guard, body in (("architecture", thin(0x01000007)), ("minimum-os", thin(minos=(15, 0))),
                            ("platform", thin(platform=6))):
            with self.subTest(guard):
                shutil.rmtree(self.root / "build" / "Recall.app", ignore_errors=True)
                self.refused(guard, "preflight", "--app", str(self.app(autoupdate_body=body)), "--revision", REVISION)
        shutil.rmtree(self.root / "build" / "Recall.app")
        universal = fat((0x01000007, thin(0x01000007)), (0x0100000C, thin()))
        code, _, err = self.check(self.app(cli_body=universal))
        self.assertEqual(code, 0, err)

    def test_accepts_a_library_marked_for_macos_and_catalyst(self):
        for platforms in ((1, 6), (6, 1)):
            with self.subTest(platforms):
                shutil.rmtree(self.root / "build" / "Recall.app", ignore_errors=True)
                app = self.app(cli_body=thin(libraries=["@rpath/libswiftSample.dylib"], folders=["/usr/lib/swift"]))
                write_signed_file(app / "Contents" / "Frameworks" / "libswiftSample.dylib", thin(platforms=platforms), state("libswiftSample"))
                code, out, err = self.check(app)
                self.assertEqual(code, 0, err)
                self.assertIn("7 signed items", out)

    def test_refuses_a_program_whose_library_is_missing(self):
        for kind in (0xC, 0x80000018, 0x8000001F):
            with self.subTest(kind):
                shutil.rmtree(self.root / "build" / "Recall.app", ignore_errors=True)
                app = self.app(cli_body=thin(libraries=["/usr/lib/libSystem.B.dylib", "@rpath/libswiftSample.dylib"], kind=kind))
                err = self.refused("libraries", "preflight", "--app", str(app), "--revision", REVISION)
                self.assertIn("recall needs libswiftSample.dylib", err)

    def test_refuses_a_program_that_looks_into_the_builders_xcode(self):
        app = self.app(cli_body=thin(folders=["@executable_path/../Frameworks", "/Applications/Xcode.app/usr/lib/swift-6.2/macosx"]))
        err = self.refused("libraries", "preflight", "--app", str(app), "--revision", REVISION)
        self.assertIn("on the Mac that built it", err)

    def test_refuses_the_builders_home_folder_in_any_file(self):
        app = self.app()
        (app / "Contents" / "Resources" / "Recall_RecallServer.bundle" / "Contents" / "Resources" / "index.html").write_text(
            f"<!doctype html>{self.home}/dev/recall/Sources/x.swift")
        err = self.refused("builder-path", "preflight", "--app", str(app), "--revision", REVISION)
        self.assertNotIn(str(self.home), err)

    def test_refuses_an_installed_copy_and_a_short_revision(self):
        installed = self.home / "Applications"
        installed.mkdir()
        app = make_app(installed)
        self.refused("input", "preflight", "--app", str(app), "--revision", REVISION)
        self.refused("usage", "preflight", "--app", str(self.app()), "--revision", "abc123")


class Release(Base):
    def test_releases_a_verified_notarized_download(self):
        app = self.app()
        before = ship.tree_digest(app)
        out = self.root / "public" / "0.2.0"
        out.parent.mkdir()
        code, text, err = self.release(app, out)
        self.assertEqual(code, 0, err)
        self.assertEqual(ship.tree_digest(app), before)
        self.assertEqual(sorted(p.relative_to(out).as_posix() for p in out.rglob("*")),
                         ["Recall-0.2.0.dmg", "SHA256SUMS", "release.json", "updates", "updates/Recall-0.2.0.zip"])
        manifest = json.loads((out / "release.json").read_text())
        self.assertEqual((manifest["version"], manifest["build"], manifest["revision"], manifest["schema"]), ("0.2.0", "0.2.0", REVISION, 10))
        self.assertEqual((manifest["teamIdentifier"], manifest["architectures"], manifest["minimumSystemVersion"]), (TEAM, ["arm64"], "14.0"))
        self.assertEqual(manifest["designatedRequirement"], requirement(ship.BUNDLE_ID))
        self.assertTrue(manifest["sparkle"])
        self.assertFalse(manifest["driveSignIn"])
        sums = (out / "SHA256SUMS").read_text().splitlines()
        for line, item in zip(sums, manifest["files"]):
            self.assertEqual(line, f"{ship.sha256(out / item['name'])}  {item['name']}")
        written = (out / "release.json").read_bytes() + (out / "SHA256SUMS").read_bytes()
        self.assertNotIn(str(self.root).encode(), written)
        self.assertNotIn(b"/", (out / "SHA256SUMS").read_bytes().replace(b"updates/", b""))
        self.assertEqual(list(out.parent.iterdir()), [out])
        self.assertEqual(self.main("verify", str(out))[0], 0)

        signs = [c for c in self.tools.calls if Path(c[0]).name == "codesign" and c[1] == "--force"]
        self.assertTrue(signs)
        for argv in signs:
            self.assertIn("--timestamp", argv)
            self.assertEqual(argv[argv.index("--sign") + 1], IDENTITY)
            self.assertNotIn("--deep", argv)
        app_signs = [c for c in signs if not c[-1].endswith(".dmg")]
        self.assertTrue(all("runtime" in c and ship.PRESERVE in c for c in app_signs))
        order = [Path(c[-1]).name for c in app_signs]
        self.assertEqual(order, ["Autoupdate", "Updater.app", "SQLCipher.framework", "Sparkle.framework", "recall", "Recall.app"])
        self.assertTrue(all(not c[-1].startswith(str(app)) for c in signs))
        notary = [c for c in self.tools.calls if c[1:3] == ["notarytool", "submit"]]
        self.assertEqual([Path(c[3]).suffix for c in notary], [".zip", ".dmg"])
        for argv in [c for c in self.tools.calls if Path(c[0]).name == "xcrun" and c[1] == "notarytool"]:
            self.assertIn("recall-notary", argv)
            self.assertFalse({"--password", "--apple-id", "--key", "--issuer", "-p"} & set(argv) - {"--keychain-profile"})

    def shipping_app(self):
        stamped = dict(timestamp=True)
        app = self.app(cli=state(ship.BUNDLE_ID, MIC, **stamped), sqlcipher=state("net.zetetic.SQLCipher", **stamped),
                       app_state=state(ship.BUNDLE_ID, MIC, **stamped))
        for path in (app / "Contents" / "Frameworks" / "Sparkle.framework",
                     app / "Contents" / "Frameworks" / "Sparkle.framework" / "Versions" / "B" / "Autoupdate",
                     app / "Contents" / "Frameworks" / "Sparkle.framework" / "Versions" / "B" / "Updater.app"):
            sig = self.tools.read_sig(path)
            sig["timestamp"] = True
            self.tools.write_sig(path, sig)
        return app

    def test_a_real_release_needs_the_decided_values(self):
        real = base64.b64encode(bytes(range(120, 152))).decode()
        values = self.root / "release-values.sh"
        previous, ship.RELEASE_VALUES = ship.RELEASE_VALUES, values
        self.addCleanup(setattr, ship, "RELEASE_VALUES", previous)

        def attempt(number, info=None, **changes):
            chosen = {"VERSION": "0.2.0", "MINIMUM_MACOS": "14.0", "FEED_PUBLIC_KEY": real, "GOOGLE_DRIVE": "off", "DECIDED": "yes"}
            chosen.update(changes)
            values.write_text("".join(f'RELEASE_{name}="{value}"\n' for name, value in chosen.items()))
            app = make_app(self.root / f"values-{number}", info={"SUPublicEDKey": real, "SUFeedURL": ship.RELEASE_FEED, **(info or {})})
            return self.main("release", "--app", str(app), "--revision", REVISION, "--notary-profile", "recall-notary",
                             "--out", str(self.root / f"out-{number}"), "--resign", "--first-release", practice=False)

        code, _, err = attempt("good")
        self.assertEqual(code, 0, err)
        for number, (info, changes) in enumerate((
            (None, {"DECIDED": "no"}),
            (None, {"DECIDED": ""}),
            (None, {"VERSION": "0.2.1"}),
            (None, {"MINIMUM_MACOS": "15.0"}),
            (None, {"FEED_PUBLIC_KEY": ""}),
            (None, {"GOOGLE_DRIVE": "on"}),
            ({"SUFeedURL": "https://updates.example.invalid/appcast.xml"}, {}),
            ({"SUPublicEDKey": FEED_KEY}, {"FEED_PUBLIC_KEY": FEED_KEY}),
        )):
            code, _, err = attempt(number, info, **changes)
            self.assertEqual(code, 1, changes)
            self.assertIn("error: release-values:", err)
            self.assertFalse((self.root / f"out-{number}").exists())

    def test_a_release_carries_exactly_the_chosen_update_key(self):
        chosen = "0pJO7UfCl2crzYu8mnVc0ZBEmAVG3YN7OmRqXhvl3fQ="
        text = ship.RELEASE_VALUES.read_text(encoding="utf-8")
        self.assertIn(f'RELEASE_FEED_PUBLIC_KEY="{chosen}"\n', text)
        for name, value in (("VERSION", "0.2.0"), ("MINIMUM_MACOS", "14.0"), ("GOOGLE_DRIVE", "off"), ("DECIDED", "yes")):
            text = re.sub(rf'^RELEASE_{name}=.*$', f'RELEASE_{name}="{value}"', text, flags=re.MULTILINE)
        values = self.root / "release-values.sh"
        values.write_text(text)
        previous, ship.RELEASE_VALUES = ship.RELEASE_VALUES, values
        self.addCleanup(setattr, ship, "RELEASE_VALUES", previous)
        other = base64.b64encode(bytes(range(120, 152))).decode()
        for built, code in ((chosen, 0), (other, 1)):
            app = make_app(self.root / f"key-{code}", info={"SUPublicEDKey": built, "SUFeedURL": ship.RELEASE_FEED})
            result, _, err = self.main("release", "--app", str(app), "--revision", REVISION, "--notary-profile", "recall-notary",
                                       "--out", str(self.root / f"key-out-{code}"), "--resign", "--first-release", practice=False)
            self.assertEqual(result, code, err)
        self.assertIn("RELEASE_FEED_PUBLIC_KEY is 0pJO7UfCl2crzYu8mnVc0ZBEmAVG3YN7OmRqXhvl3fQ=, but the app was built with", err)

    def test_ships_the_exact_signatures_of_a_timestamped_build(self):
        app = self.shipping_app()
        cdhash = ship.signature(self.tools, app)["cdhash"]
        out = self.root / "out"
        code, _, err = self.main("release", "--app", str(app), "--revision", REVISION, "--notary-profile", "recall-notary",
                                 "--out", str(out), "--first-release", "--cdhash", cdhash.upper())
        self.assertEqual(code, 0, err)
        self.assertEqual(json.loads((out / "release.json").read_text())["cdhash"], cdhash)
        signs = [c for c in self.tools.calls if Path(c[0]).name == "codesign" and c[1] == "--force"]
        self.assertEqual([Path(c[-1]).suffix for c in signs], [".dmg"])

    def test_refuses_a_different_build_or_one_without_timestamps(self):
        app = self.shipping_app()
        self.refused("cdhash", "release", "--app", str(app), "--revision", REVISION, "--notary-profile", "recall-notary",
                     "--out", str(self.root / "out"), "--first-release", "--cdhash", "0" * 40)
        shutil.rmtree(app)
        self.refused("timestamp", "release", "--app", str(self.app()), "--revision", REVISION, "--notary-profile", "recall-notary",
                     "--out", str(self.root / "out"), "--first-release")
        self.assertFalse([c for c in self.tools.calls if c[1:2] == ["notarytool"] or c[1:2] == ["--force"]])

    def test_refuses_a_release_without_the_update_feed_before_any_upload(self):
        out = self.root / "out"
        self.refused("updates", "release", "--app", str(self.app(sparkle=False)), "--revision", REVISION,
                     "--notary-profile", "recall-notary", "--out", str(out), "--resign", "--first-release")
        self.assertFalse(out.exists())
        self.assertFalse([c for c in self.tools.calls if c[1:2] == ["notarytool"] or c[1:2] == ["--force"]])

    def test_refuses_and_publishes_nothing_when_notarization_fails(self):
        for label in ("app", "dmg"):
            with self.subTest(label):
                self.tools.notary = {"app": "Accepted", "dmg": "Accepted", label: "Invalid"}
                out = self.root / f"out-{label}"
                code, _, err = self.release(self.app() if label == "app" else self.root / "build" / "Recall.app", out)
                self.assertEqual(code, 1)
                self.assertIn("error: notarization:", err)
                log = Path(err.strip().rsplit("; read ", 1)[1])
                self.assertEqual(log.name, f"{label}-log.json")
                self.assertTrue((log.parent / f"{label}-submit.json").is_file(), err)
                self.assertFalse(out.exists())
                self.assertEqual([p.name for p in self.root.iterdir() if p.name.startswith(".out")], [])

    def test_refuses_when_re_signing_changes_the_designated_requirement(self):
        self.tools.change_requirement = True
        out = self.root / "out"
        code, _, err = self.release(self.app(), out)
        self.assertEqual(code, 1)
        self.assertIn("error: identity: re-signing changed the requirement", err)
        self.assertFalse(out.exists())
        self.assertFalse([c for c in self.tools.calls if c[1:2] == ["notarytool"]])

    def test_never_repeats_or_keeps_the_signers_name(self):
        name = "Example Maker"
        out = self.root / "named"
        real = self.tools.codesign
        self.tools.codesign = lambda args: done(1, err=f'unable to build chain for signer "{name}"') if args[0] == "--force" else real(args)
        code, printed, err = self.release(self.app(), out)
        self.assertEqual(code, 1)
        self.assertIn("error: sign: codesign exited 1", err)
        self.assertNotIn(name, printed + err)
        self.tools.codesign = real
        code, printed, err = self.release(self.root / "build" / "Recall.app", out)
        self.assertEqual(code, 0, err)
        self.assertNotIn(name, printed + err + (out / "release.json").read_text() + (out / "SHA256SUMS").read_text())
        work = self.root / "work"
        work.mkdir()
        self.assertEqual(ship.signing_identity(self.tools, self.root / "build" / "Recall.app", work), IDENTITY)
        self.assertEqual(list(work.iterdir()), [])

    def test_refuses_a_requirement_that_names_the_signer(self):
        named = state(ship.BUNDLE_ID)
        named["requirement"] += ' and certificate leaf[subject.CN] = "Example Maker"'
        err = self.refused("signature", "preflight", "--app", str(self.app(app_state=named)), "--revision", REVISION)
        self.assertNotIn("Example Maker", err)

    def test_refuses_an_existing_output_folder_before_any_work(self):
        out = self.root / "out"
        out.mkdir()
        self.refused("output", "release", "--app", str(self.app()), "--revision", REVISION,
                     "--notary-profile", "recall-notary", "--out", str(out))
        self.assertEqual(self.tools.calls, [])

    def test_needs_the_previous_release_or_an_explicit_first_release(self):
        out = self.root / "out"
        err = self.refused("usage", "release", "--app", str(self.app()), "--revision", REVISION,
                           "--notary-profile", "recall-notary", "--out", str(out), "--resign")
        self.assertIn("--previous <last release>/release.json, or --first-release", err)
        self.assertEqual(self.tools.calls, [])
        self.refused("manifest", "release", "--app", str(self.root / "build" / "Recall.app"), "--revision", REVISION,
                     "--notary-profile", "recall-notary", "--out", str(out), "--resign", "--previous", str(self.root / "missing.json"))
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as raised:
            ship.main(["release", "--app", "x", "--revision", REVISION, "--notary-profile", "recall-notary", "--out", str(out),
                       "--first-release", "--previous", "release.json"], self.tools)
        self.assertEqual(raised.exception.code, 2)
        self.assertFalse(out.exists())

    def test_refuses_a_previous_release_on_another_schema_or_an_older_version(self):
        first = self.root / "first"
        self.assertEqual(self.release(self.app(), first)[0], 0)
        shutil.rmtree(self.root / "build" / "Recall.app")
        newer = self.app(info={"RecallRevision": "c" * 40, "CFBundleShortVersionString": "0.3.0", "CFBundleVersion": "0.3.0"})
        argv = ("release", "--app", str(newer), "--revision", "c" * 40, "--notary-profile", "recall-notary", "--resign")
        for guard, change in (
            ("manifest", {"schema": 9}),
            ("manifest", {"schema": 11}),
            ("continuity", {"version": "0.3.0"}),
            ("continuity", {"build": "0.3.0"}),
            ("continuity", {"revision": "c" * 40}),
        ):
            with self.subTest(change=change):
                moved = json.loads((first / "release.json").read_text())
                moved.update(change)
                for item in moved["files"]:
                    item["name"] = item["name"].replace("0.2.0", moved["version"])
                path = self.root / "old" / "release.json"
                path.parent.mkdir(exist_ok=True)
                path.write_text(json.dumps(moved))
                self.refused(guard, *argv, "--out", str(self.root / "second"), "--previous", str(path))
                self.assertFalse((self.root / "second").exists())

    def test_continuity_with_the_previous_release(self):
        first = self.root / "first"
        self.assertEqual(self.release(self.app(), first)[0], 0)
        shutil.rmtree(self.root / "build" / "Recall.app")
        same = self.app(info={"RecallRevision": "c" * 40})
        code, _, err = self.main("release", "--app", str(same), "--revision", "c" * 40, "--notary-profile", "recall-notary",
                                 "--out", str(self.root / "second"), "--resign", "--previous", str(first / "release.json"))
        self.assertIn("error: continuity: build 0.2.0 must be higher", err)
        shutil.rmtree(self.root / "build" / "Recall.app")
        newer = self.app(info={"RecallRevision": "c" * 40, "CFBundleShortVersionString": "0.3.0", "CFBundleVersion": "0.3.0"})
        code, _, err = self.main("release", "--app", str(newer), "--revision", "c" * 40, "--notary-profile", "recall-notary",
                                 "--out", str(self.root / "second"), "--resign", "--previous", str(first / "release.json"))
        self.assertEqual(code, 0, err)
        moved = json.loads((first / "release.json").read_text())
        moved["designatedRequirement"] += " and true"
        (self.root / "other.json").write_text(json.dumps(moved))
        self.refused("continuity", "release", "--app", str(newer), "--revision", "c" * 40, "--notary-profile", "recall-notary",
                     "--out", str(self.root / "third"), "--resign", "--previous", str(self.root / "other.json"))


class Sequence(Base):
    def setUp(self):
        super().setUp()
        self.first = self.root / "first"
        self.assertEqual(self.release(self.app(), self.first)[0], 0)
        shutil.rmtree(self.root / "build" / "Recall.app")
        newer = self.app(info={"RecallRevision": "c" * 40, "CFBundleShortVersionString": "0.3.0", "CFBundleVersion": "0.3.0"})
        self.second = self.root / "second"
        code, _, err = self.main("release", "--app", str(newer), "--revision", "c" * 40, "--notary-profile", "recall-notary",
                                 "--out", str(self.second), "--resign", "--previous", str(self.first))
        self.assertEqual(code, 0, err)
        self.tools.calls.clear()

    def test_checks_a_release_folder_offline_against_its_predecessor(self):
        code, out, err = self.main("sequence", str(self.second), "--previous", str(self.first / "release.json"))
        self.assertEqual(code, 0, err)
        self.assertIn("Recall 0.3.0 (build 0.3.0, schema 10) follows the previous release", out)
        code, out, err = self.main("sequence", str(self.first), "--first-release")
        self.assertEqual(code, 0, err)
        self.assertIn("is the first signed release", out)
        self.refused("continuity", "sequence", str(self.first), "--previous", str(self.second / "release.json"))
        self.refused("continuity", "sequence", str(self.first), "--previous", str(self.first / "release.json"))
        self.refused("usage", "sequence", str(self.second))
        self.refused("manifest", "sequence", str(self.second), "--previous", str(self.root))
        self.assertEqual(self.tools.calls, [])

    def test_refuses_a_changed_folder_or_another_schema(self):
        zipped = self.second / "updates" / "Recall-0.3.0.zip"
        zipped.write_text(zipped.read_text() + " ")
        self.refused("checksums", "sequence", str(self.second), "--previous", str(self.first / "release.json"))
        manifest = json.loads((self.first / "release.json").read_text())
        manifest["schema"] = 11
        (self.first / "release.json").write_text(json.dumps(manifest, indent=2) + "\n")
        self.refused("manifest", "sequence", str(self.first), "--first-release")


class Verify(Base):
    def setUp(self):
        super().setUp()
        self.out = self.root / "out"
        code, _, err = self.release(self.app(), self.out)
        self.assertEqual(code, 0, err)

    def test_refuses_changed_or_unexpected_files(self):
        dmg = self.out / "Recall-0.2.0.dmg"
        original = dmg.read_bytes()
        dmg.write_bytes(original + b" ")
        self.refused("checksums", "verify", str(self.out))
        dmg.write_bytes(original)
        (self.out / ".DS_Store").write_text("x")
        self.refused("contents", "verify", str(self.out))
        (self.out / ".DS_Store").unlink()
        manifest = json.loads((self.out / "release.json").read_text())
        manifest["files"][1]["name"] = "../Recall-0.2.0.zip"
        (self.out / "release.json").write_text(json.dumps(manifest))
        self.refused("manifest", "verify", str(self.out))

    def test_refuses_a_manifest_without_the_update_feed(self):
        manifest = json.loads((self.out / "release.json").read_text())
        manifest["sparkle"] = False
        (self.out / "release.json").write_text(json.dumps(manifest, indent=2) + "\n")
        self.refused("manifest", "verify", str(self.out))

    def test_refuses_a_manifest_on_another_schema(self):
        manifest = json.loads((self.out / "release.json").read_text())
        for schema in (9, 11, True, "10"):
            manifest["schema"] = schema
            (self.out / "release.json").write_text(json.dumps(manifest, indent=2) + "\n")
            self.refused("manifest", "verify", str(self.out))

    def test_refuses_a_disk_image_and_update_zip_that_differ(self):
        data = json.loads((self.out / "updates" / "Recall-0.2.0.zip").read_text())
        page = Path(data["snapshot"]) / "Recall.app" / "Contents" / "Resources" / "Recall_RecallServer.bundle" / "Contents" / "Resources" / "index.html"
        page.write_text("<!doctype html><p>changed</p>")
        self.refused("disk-image", "verify", str(self.out))

    def image(self):
        return Path(json.loads((self.out / "Recall-0.2.0.dmg").read_text())["snapshot"])

    def test_the_window_files_are_in_place_before_the_image_is_signed(self):
        hidden = sorted(p.name for p in self.image().iterdir() if p.name.startswith("."))
        self.assertEqual(hidden, [".DS_Store", ".background.tiff"])
        self.assertEqual((self.image() / ".DS_Store").read_bytes(), ship.disk_image.finder_settings("Recall 0.2.0"))
        steps = [c for c in self.tools.calls if c[1] in ("swift", "create") or c[1:3] == ["notarytool", "submit"]
                 or c[1] == "--force" and c[-1].endswith(".dmg")]
        self.assertEqual([c[1] for c in steps], ["swift", "notarytool", "create", "--force", "notarytool"])
        self.assertEqual(steps[2][steps[2].index("-volname") + 1], "Recall 0.2.0")

    def test_refuses_any_other_hidden_item(self):
        for make in (lambda p: p.write_text("extra"), lambda p: p.mkdir(), lambda p: os.symlink("/", p)):
            extra = self.image() / ".extra"
            make(extra)
            self.refused("disk-image", "verify", str(self.out))
            shutil.rmtree(extra) if extra.is_dir() and not extra.is_symlink() else extra.unlink()
        self.assertEqual(self.main("verify", str(self.out))[0], 0)

    def test_refuses_a_missing_empty_linked_or_folder_window_file(self):
        for name in (".DS_Store", ".background.tiff"):
            path = self.image() / name
            original = path.read_bytes()
            copy = self.root / f"copy{name}"
            copy.write_bytes(original)
            for make in (lambda: None, lambda: path.write_bytes(b""), lambda: os.symlink("/Applications", path),
                         lambda: os.symlink(copy, path), path.mkdir):
                path.unlink()
                make()
                self.refused("disk-image", "verify", str(self.out))
                if path.is_dir() and not path.is_symlink():
                    path.rmdir()
                elif path.is_symlink() or path.exists():
                    path.unlink()
                path.write_bytes(original)
        self.assertEqual(self.main("verify", str(self.out))[0], 0)

    def test_refuses_finder_settings_this_script_did_not_write(self):
        path = self.image() / ".DS_Store"
        original = path.read_bytes()
        for data in (b"junk", ship.disk_image.finder_settings("Recall 9.9.9"), original + b"/Volumes/Work", original[:-1]):
            path.write_bytes(data)
            self.refused("disk-image", "verify", str(self.out))

    def test_refuses_a_window_picture_that_is_not_one_or_names_the_builder(self):
        path = self.image() / ".background.tiff"
        original = path.read_bytes()
        path.write_bytes(b"hello")
        self.refused("disk-image", "verify", str(self.out))
        for text in ("/Users/example/build", f"/Volumes/Work/{self.home.name}/build", "/private/tmp/build", "/var/folders/a/b"):
            for code in ("utf-8", "utf-16-be"):
                path.write_bytes(original + text.encode(code))
                self.refused("builder-path", "verify", str(self.out))

    def test_a_version_too_long_for_finder_is_refused_plainly(self):
        folder = self.root / "window"
        with self.assertRaises(ship.Refusal) as refused:
            ship.draw_window(self.tools, folder, "1." + "2" * 30)
        self.assertIn("install-window", str(refused.exception))
        self.assertFalse(any(folder.iterdir()))

    def test_a_window_that_cannot_be_drawn_stops_before_anything_is_sent(self):
        out = self.root / "other"
        for picture in (b"", b"hello", b"II*\0 /Users/example/build"):
            self.tools.picture = picture
            self.tools.calls.clear()
            code, _, err = self.release(self.root / "build" / "Recall.app", out)
            self.assertEqual(code, 1, err)
            self.assertFalse(out.exists())
            self.assertFalse([c for c in self.tools.calls if c[1] == "notarytool"])

    def test_refuses_a_disk_image_without_a_stapled_ticket(self):
        dmg = self.out / "Recall-0.2.0.dmg"
        data = json.loads(dmg.read_text())
        data["ticket"] = False
        dmg.write_text(json.dumps(data, sort_keys=True))
        manifest = json.loads((self.out / "release.json").read_text())
        manifest["files"][0].update(bytes=dmg.stat().st_size, sha256=ship.sha256(dmg))
        (self.out / "release.json").write_text(json.dumps(manifest, indent=2) + "\n")
        (self.out / "SHA256SUMS").write_text("".join(f"{f['sha256']}  {f['name']}\n" for f in manifest["files"]))
        self.refused("staple", "verify", str(self.out))


if __name__ == "__main__":
    unittest.main()
