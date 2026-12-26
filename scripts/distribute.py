import argparse
import base64
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import stat
import struct
import subprocess
import sys
import tempfile
from urllib.parse import urlsplit


def sibling(name):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).resolve().with_name(f"{name}.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


disk_image = sibling("disk_image")

BUNDLE_ID = "io.github.harsha0912.recall"
EXECUTABLE = "RecallApp"
CLI = "recall"
MICROPHONE = "com.apple.security.device.audio-input"
CODESIGN = "/usr/bin/codesign"
XCRUN = "/usr/bin/xcrun"
DITTO = "/usr/bin/ditto"
HDIUTIL = "/usr/bin/hdiutil"
WINDOW_PICTURE = Path(__file__).resolve().with_name("make-install-picture.swift")
SPCTL = "/usr/sbin/spctl"
COPY = ("--norsrc", "--noextattr", "--noqtn", "--noacl")
PRESERVE = "--preserve-metadata=identifier,entitlements,requirements,flags,runtime"
DEVELOPER_ID = "Developer ID Application: "
CHAIN = ("Developer ID Certification Authority", "Apple Root CA")
BUNDLE_SUFFIXES = (".app", ".framework", ".xpc", ".appex", ".bundle", ".plugin")
VERIFICATION_KEYS = ("RecallVerificationOnly", "RecallVerificationRevision")
CHANNEL_KEYS = ("RecallUpdateChannel", "RecallUpdateReviewKey", "RecallUpdateSequence")
DRIVE_KEYS = ("RecallGoogleClientID", "RecallGoogleClientSecret")
RELEASE_VALUES = Path(__file__).resolve().parent / "release-values.sh"
RELEASE_FEED = "https://github.com/Harsha0912/recall/releases/latest/download/appcast.xml"
LICENSES_HEADING = "Recall and the software it includes\n"
SPARKLE_REQUIRED = {"SUFeedURL": str, "SUPublicEDKey": str, "SUVerifyUpdateBeforeExtraction": bool, "SURequireSignedFeed": bool}
SPARKLE_OPT_IN = ("SUEnableAutomaticChecks", "SUAutomaticallyUpdate")
FEED_FAILURE_EXPIRY = "SUSignedFeedFailureExpirationInterval"
UPDATE_SCHEMA = 10
ARCHS = {0x0100000C: "arm64", 0x01000007: "x86_64", 0x00000007: "i386", 0x0000000C: "arm"}
MACOS_PLATFORM = 1
LC_BUILD_VERSION = 0x32
LC_VERSION_MIN_MACOSX = 0x24
LOADED_LIBRARIES = (0xC, 0x80000018, 0x8000001F)
LC_RPATH = 0x8000001C
VERSION = re.compile(r"[0-9]+(\.[0-9]+){0,3}")
REVISION = re.compile(r"[0-9a-f]{40}")
TEAM = re.compile(r"[A-Z0-9]{10}")
PROFILE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,63}")
SUBMISSION = re.compile(r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")
MANIFEST_KEYS = (
    "format", "version", "build", "revision", "schema", "minimumSystemVersion", "architectures",
    "bundleIdentifier", "teamIdentifier", "designatedRequirement", "cdhash", "files",
    "notarized", "stapled", "driveSignIn", "sparkle",
)


class Refusal(Exception):
    pass


def refuse(guard, detail):
    raise Refusal(f"{guard}: {detail}")


class Tools:
    def __init__(self, home):
        self.home = home

    def run(self, argv):
        env = dict(os.environ, LC_ALL="C")
        return subprocess.run([str(a) for a in argv], stdin=subprocess.DEVNULL, capture_output=True, text=True, env=env)

    def show(self, path):
        text = str(path)
        home = str(self.home).rstrip("/")
        return text.replace(home + "/", "~/") if home and home != "/" else text


def call(tools, argv, guard):
    result = tools.run(argv)
    if result.returncode != 0:
        if str(argv[0]) == CODESIGN:
            refuse(guard, f"codesign exited {result.returncode}")
        lines = (result.stderr or result.stdout or "").strip().splitlines()
        refuse(guard, f"{Path(str(argv[0])).name} exited {result.returncode}: {tools.show(lines[-1]) if lines else 'no output'}")
    return result


def version_tuple(text, guard):
    if not isinstance(text, str) or not VERSION.fullmatch(text):
        refuse(guard, f"not a dotted version: {text!r}")
    parts = [int(p) for p in text.split(".")]
    return tuple(parts + [0] * (4 - len(parts)))


def macho_slices(path):
    with open(path, "rb") as stream:
        head = stream.read(8)
        if len(head) < 8:
            return None
        big = struct.unpack(">I", head[:4])[0]
        little = struct.unpack("<I", head[:4])[0]
        if big in (0xCAFEBABE, 0xCAFEBABF):
            count = struct.unpack(">I", head[4:8])[0]
            if not 0 < count <= 16:
                return None
            wide = big == 0xCAFEBABF
            entries = []
            for _ in range(count):
                raw = stream.read(32 if wide else 20)
                if len(raw) < (32 if wide else 20):
                    refuse("mach-o", "truncated universal header")
                if wide:
                    cpu, _, offset, size = struct.unpack(">iiQQ", raw[:24])
                else:
                    cpu, _, offset, size = struct.unpack(">iiII", raw[:16])
                entries.append((cpu & 0xFFFFFFFF, offset))
            return [slice_info(stream, offset, cpu) for cpu, offset in entries]
        if little in (0xFEEDFACF, 0xFEEDFACE):
            return [slice_info(stream, 0, None)]
        return None


def slice_info(stream, offset, expected_cpu):
    stream.seek(offset)
    raw = stream.read(32)
    if len(raw) < 28:
        refuse("mach-o", "truncated header")
    magic, cpu = struct.unpack("<II", raw[:8])
    if expected_cpu is not None and cpu != expected_cpu:
        refuse("mach-o", "universal slice does not match its header")
    arch = ARCHS.get(cpu, hex(cpu))
    if magic != 0xFEEDFACF:
        return {"arch": arch, "platform": None, "minos": None, "libraries": [], "folders": []}
    ncmds, size = struct.unpack("<II", raw[16:24])
    commands = stream.read(size)
    if len(commands) < size or ncmds > 4096:
        refuse("mach-o", "truncated load commands")
    platform = minos = None
    libraries, folders = [], []
    at = 0
    for _ in range(ncmds):
        if at + 8 > size:
            refuse("mach-o", "load command outside its table")
        cmd, length = struct.unpack("<II", commands[at:at + 8])
        if length < 8 or at + length > size:
            refuse("mach-o", "malformed load command")
        if cmd == LC_BUILD_VERSION and length >= 16:
            kind, value = struct.unpack("<II", commands[at + 8:at + 16])
            if platform is None or kind == MACOS_PLATFORM:
                platform, minos = kind, (value >> 16, (value >> 8) & 0xFF, value & 0xFF, 0)
        elif cmd in LOADED_LIBRARIES or cmd == LC_RPATH:
            start = struct.unpack("<I", commands[at + 8:at + 12])[0] if length >= 12 else 0
            if not 12 <= start < length:
                refuse("mach-o", "malformed library path")
            text = commands[at + start:at + length].split(b"\0", 1)[0].decode("utf-8", "replace")
            (folders if cmd == LC_RPATH else libraries).append(text)
        elif cmd == LC_VERSION_MIN_MACOSX and length >= 12 and platform is None:
            value = struct.unpack("<I", commands[at + 8:at + 12])[0]
            platform, minos = MACOS_PLATFORM, (value >> 16, (value >> 8) & 0xFF, value & 0xFF, 0)
        at += length
    return {"arch": arch, "platform": platform, "minos": minos, "libraries": libraries, "folders": folders}


def regular_files(root):
    for folder, dirs, files in os.walk(root, followlinks=False):
        dirs.sort()
        for name in sorted(files):
            path = Path(folder) / name
            if not path.is_symlink() and path.is_file():
                yield path


def read_plist(path, guard):
    try:
        with open(path, "rb") as stream:
            data = plistlib.load(stream)
    except (OSError, plistlib.InvalidFileException, ValueError) as error:
        refuse(guard, f"unreadable property list ({type(error).__name__})")
    if not isinstance(data, dict):
        refuse(guard, "property list is not a dictionary")
    return data


def main_executable(bundle):
    candidates = [bundle / "Contents" / "Info.plist", bundle / "Versions" / "Current" / "Resources" / "Info.plist",
                  bundle / "Resources" / "Info.plist", bundle / "Info.plist"]
    name = None
    for plist in candidates:
        if plist.is_file():
            try:
                with open(plist, "rb") as stream:
                    name = plistlib.load(stream).get("CFBundleExecutable")
            except (OSError, plistlib.InvalidFileException, ValueError, AttributeError):
                name = None
            break
    if bundle.suffix == ".framework":
        name = name or bundle.stem
        root = bundle / "Versions" / "Current" if (bundle / "Versions").is_dir() else bundle
        exe = root / name
    elif (bundle / "Contents").is_dir():
        exe = bundle / "Contents" / "MacOS" / name if name else None
    else:
        exe = bundle / name if name else None
    if exe is None or not exe.is_file():
        return None
    real = Path(os.path.realpath(exe))
    return real if macho_slices(real) is not None else None


def inventory(app):
    app = Path(os.path.realpath(app))
    machos = {}
    bundles = []
    for path in regular_files(app):
        slices = macho_slices(path)
        if slices is not None:
            machos[Path(os.path.realpath(path))] = slices
    for folder, dirs, _ in os.walk(app, followlinks=False):
        for name in sorted(dirs):
            path = Path(folder) / name
            if path.suffix in BUNDLE_SUFFIXES and not path.is_symlink() and main_executable(path) is not None:
                bundles.append(path)
    mains = {main_executable(b) for b in bundles} | {main_executable(app)}
    standalone = [p for p in machos if p not in mains]
    nested = sorted(standalone + bundles, key=lambda p: (-len(p.parts), str(p)))
    return machos, nested + [app]


def check_machos(tools, machos, minimum):
    for path, slices in machos.items():
        where = tools.show(path)
        archs = [s["arch"] for s in slices]
        if "arm64" not in archs:
            refuse("architecture", f"{where} has no arm64 code ({', '.join(archs)})")
        for item in slices:
            if item["platform"] != MACOS_PLATFORM or item["minos"] is None:
                refuse("platform", f"{where} ({item['arch']}) is not built for macOS")
            if item["minos"] > minimum:
                refuse("minimum-os", f"{where} needs macOS {'.'.join(map(str, item['minos'][:3]))}, above the app's minimum")


def check_libraries(app, machos):
    for program in (EXECUTABLE, CLI):
        for item in machos.get(app / "Contents" / "MacOS" / program, []):
            if any(folder.startswith("/") and not folder.startswith("/usr/lib/") for folder in item["folders"]):
                refuse("libraries", f"{program} looks for libraries on the Mac that built it")
            for library in item["libraries"]:
                if library.startswith("@rpath/") and not (app / "Contents" / "Frameworks" / library[7:]).is_file():
                    refuse("libraries", f"{program} needs {library[7:]}, but the app doesn't have it")


def scan_for(root, needle):
    hits = 0
    overlap = len(needle) - 1
    for path in regular_files(root):
        tail = b""
        with open(path, "rb") as stream:
            while True:
                chunk = stream.read(1 << 20)
                if not chunk:
                    break
                if needle in tail + chunk:
                    hits += 1
                    break
                tail = chunk[-overlap:] if overlap else b""
    return hits


def check_private_paths(tools, root):
    home = str(tools.home).rstrip("/")
    if not home or home == "/":
        refuse("builder-path", "cannot tell the builder's home folder")
    hits = scan_for(root, (home + "/").encode())
    if hits:
        refuse("builder-path", f"{hits} file(s) contain the builder's home folder path. Build from a clean checkout outside the home folder")


def signature(tools, path):
    result = tools.run([CODESIGN, "-dvvv", "-r-", path])
    text = (result.stdout or "") + "\n" + (result.stderr or "")
    where = tools.show(path)
    if result.returncode != 0:
        refuse("signature", f"{where} is not signed" if "not signed at all" in text else f"cannot read the signature of {where}")
    lines = text.splitlines()

    def field(key):
        values = [line[len(key) + 1:].strip() for line in lines if line.startswith(key + "=")]
        return values[0] if values else None

    flags = re.search(r"\bflags=0x([0-9a-f]+)\(([^)]*)\)", text)
    requirement = [line[len("designated => "):].strip() for line in lines if line.startswith("designated => ")]
    return {
        "identifier": field("Identifier"),
        "team": field("TeamIdentifier"),
        "authorities": [line[len("Authority="):] for line in lines if line.startswith("Authority=")],
        "timestamp": field("Timestamp") is not None,
        "adhoc": field("Signature") == "adhoc",
        "flags": int(flags.group(1), 16) if flags else 0,
        "runtime": bool(flags) and "runtime" in flags.group(2).split(","),
        "cdhash": (field("CDHash") or "").lower(),
        "requirement": requirement[0] if len(requirement) == 1 else None,
    }


def entitlements(tools, path):
    result = call(tools, [CODESIGN, "-d", "--entitlements", "-", "--xml", path], "entitlements")
    text = result.stdout or ""
    start = min([i for i in (text.find("<?xml"), text.find("<plist")) if i >= 0], default=-1)
    if start < 0:
        return {}
    try:
        data = plistlib.loads(text[start:].encode())
    except (plistlib.InvalidFileException, ValueError):
        refuse("entitlements", f"unreadable entitlements in {tools.show(path)}")
    if not isinstance(data, dict):
        refuse("entitlements", f"entitlements of {tools.show(path)} are not a dictionary")
    return data


def require_developer_id(tools, path, sig, timestamped):
    where = tools.show(path)
    if sig["adhoc"]:
        refuse("signature", f"{where} is signed ad hoc")
    if not sig["authorities"] or not sig["authorities"][0].startswith(DEVELOPER_ID) or tuple(sig["authorities"][1:3]) != CHAIN:
        refuse("signature", f"{where} is not signed with a Developer ID Application certificate")
    if not sig["team"] or not TEAM.fullmatch(sig["team"]):
        refuse("signature", f"{where} has no team identifier")
    if not sig["requirement"]:
        refuse("signature", f"{where} has no designated requirement")
    if "subject.CN" in sig["requirement"]:
        refuse("signature", f"{where} names its signer in the designated requirement")
    if not sig["runtime"]:
        refuse("hardened-runtime", f"{where} is not signed with the hardened runtime")
    if timestamped and not sig["timestamp"]:
        refuse("timestamp", f"{where} has no secure timestamp")


def code_signatures(tools, items, timestamped):
    found = []
    team = None
    for path in items:
        sig = signature(tools, path)
        require_developer_id(tools, path, sig, timestamped)
        if team is not None and sig["team"] != team:
            refuse("team", f"{tools.show(path)} is signed by a different team")
        team = sig["team"]
        ents = entitlements(tools, path)
        if ents.get("com.apple.security.get-task-allow"):
            refuse("entitlements", f"{tools.show(path)} allows debugging (get-task-allow)")
        found.append((path, sig, ents))
    return found


def check_licenses(app):
    path = app / "Contents" / "Resources" / "Licenses.txt"
    try:
        text = path.read_text(encoding="utf-8") if path.is_file() and not path.is_symlink() else ""
    except (OSError, UnicodeDecodeError):
        text = ""
    if not text.startswith(LICENSES_HEADING):
        refuse("licenses", "the app has no license notices for the software it includes; build it with scripts/build-app.sh")


def bundle_facts(app, revision, publish_drive_client):
    info = read_plist(app / "Contents" / "Info.plist", "info-plist")
    if info.get("CFBundleIdentifier") != BUNDLE_ID or info.get("CFBundleExecutable") != EXECUTABLE:
        refuse("info-plist", "not a Recall.app bundle")
    version, build = info.get("CFBundleShortVersionString"), info.get("CFBundleVersion")
    version_tuple(version, "version")
    version_tuple(build, "version")
    minimum = info.get("LSMinimumSystemVersion")
    if version_tuple(minimum, "minimum-os") < (14, 0, 0, 0):
        refuse("minimum-os", "Recall needs macOS 14 or newer")
    for key in VERIFICATION_KEYS:
        if key in info:
            refuse("verification-build", "verification-only builds are never distributed")
    for key in CHANNEL_KEYS:
        if key in info:
            refuse("update-channel", "attended update-channel builds are never distributed")
    stamped = info.get("RecallRevision")
    if not isinstance(stamped, str) or not REVISION.fullmatch(stamped):
        refuse("revision", "the bundle has no clean source revision; build from a clean checkout")
    if stamped != revision:
        refuse("revision", f"the bundle was built from {stamped[:12]}, not {revision[:12]}")
    schema = info.get("RecallSchemaVersion")
    if not isinstance(schema, int) or isinstance(schema, bool) or schema < 1:
        refuse("schema", "the bundle has no schema version")
    if schema != UPDATE_SCHEMA:
        refuse("schema", f"signed updates ship schema {UPDATE_SCHEMA} only, not {schema}; a new schema needs a reviewed update migration first")
    drive = any(key in info for key in DRIVE_KEYS)
    if drive and not all(isinstance(info.get(key), str) and re.fullmatch(r"[A-Za-z0-9._-]+", info[key]) for key in DRIVE_KEYS):
        refuse("drive-client", "the bundle has a damaged or incomplete Google client, so nobody could sign in to Drive; build it again")
    if drive and not publish_drive_client:
        refuse("drive-client", "the bundle embeds a Google client ID and secret; pass --publish-drive-client to publish them")
    sparkle = sparkle_facts(app, info)
    return {"info": info, "version": version, "build": build, "minimum": minimum, "schema": schema,
            "drive": drive, "sparkle": sparkle}


def check_release_values(facts):
    values = dict(re.findall(r'^(RELEASE_[A-Z_]+)="([^"]*)"$', RELEASE_VALUES.read_text(encoding="utf-8"), re.MULTILINE))
    if values.get("RELEASE_DECIDED") != "yes":
        refuse("release-values", "the values in scripts/release-values.sh aren't decided yet; pass --practice for a practice release")
    info = facts["info"]
    expected = {
        "RELEASE_VERSION": facts["version"], "RELEASE_MINIMUM_MACOS": facts["minimum"],
        "RELEASE_FEED_PUBLIC_KEY": info["SUPublicEDKey"], "RELEASE_GOOGLE_DRIVE": "on" if facts["drive"] else "off",
    }
    for name, built in expected.items():
        if values.get(name) != built:
            refuse("release-values", f"{name} is {values.get(name) or 'missing'}, but the app was built with {built}")
    if info["SUFeedURL"] != RELEASE_FEED:
        refuse("release-values", f"the app gets its updates from {info['SUFeedURL']}, not from {RELEASE_FEED}")
    key = base64.b64decode(info["SUPublicEDKey"])
    if len(set(key)) < 16 or all(byte < 128 for byte in key):
        refuse("release-values", "the update key is a made-up one")


def secure_feed(text):
    try:
        url = urlsplit(text)
        return url.scheme.lower() == "https" and bool(url.hostname) and url.username is None and url.password is None
    except ValueError:
        return False


def public_key(text):
    try:
        key = base64.b64decode(text, validate=True)
    except ValueError:
        return False
    return len(key) == 32 and any(key) and base64.b64encode(key).decode() == text


def sparkle_facts(app, info):
    if not any(k.startswith("SU") for k in info):
        refuse("updates", "a public build must include the signed update feed; set scripts/release-values.sh and build with RECALL_SHIPPING=1")
    for key, kind in SPARKLE_REQUIRED.items():
        if not isinstance(info.get(key), kind):
            refuse("updates", f"{key} is missing or invalid")
    if not secure_feed(info["SUFeedURL"]):
        refuse("updates", "SUFeedURL must be an HTTPS address with a host and no user name or password")
    if not public_key(info["SUPublicEDKey"]):
        refuse("updates", "SUPublicEDKey must be a non-zero 32-byte EdDSA public key in canonical base64")
    if info["SUVerifyUpdateBeforeExtraction"] is not True or info["SURequireSignedFeed"] is not True:
        refuse("updates", "updates must be verified before extraction and come from a signed feed")
    expiry = info.get(FEED_FAILURE_EXPIRY)
    if type(expiry) not in (int, float) or expiry != 0:
        refuse("updates", f"{FEED_FAILURE_EXPIRY} must be 0, so a feed that fails its signature check is never accepted later")
    for key in SPARKLE_OPT_IN:
        if info.get(key) is not False:
            refuse("updates", f"{key} must be NO until the person opts in")
    if info.get("SUEnableJavaScript", False) is not False:
        refuse("updates", "SUEnableJavaScript must stay off")
    if not (app / "Contents" / "Frameworks" / "Sparkle.framework").is_dir():
        refuse("updates", "Sparkle keys are set but Sparkle.framework is missing")
    return True


def preflight(tools, app, revision, publish_drive_client):
    if not REVISION.fullmatch(revision or ""):
        refuse("usage", "--revision must be a full 40-character commit")
    if app.is_symlink() or not app.is_dir() or app.suffix != ".app":
        refuse("input", f"{tools.show(app)} is not an app bundle")
    real = Path(os.path.realpath(app))
    home = Path(os.path.realpath(tools.home))
    for installed in (Path("/Applications"), home / "Applications"):
        if real == installed or installed in real.parents:
            refuse("input", "use the signed build product, not an installed copy")
    facts = bundle_facts(real, revision, publish_drive_client)
    check_licenses(real)
    machos, items = inventory(real)
    check_machos(tools, machos, version_tuple(facts["minimum"], "minimum-os"))
    check_libraries(real, machos)
    check_private_paths(tools, real)
    call(tools, [CODESIGN, "--verify", "--strict", "--deep", real], "signature")
    signed = code_signatures(tools, items, timestamped=False)
    app_sig, app_ents = signed[-1][1], signed[-1][2]
    if app_sig["identifier"] != BUNDLE_ID:
        refuse("identity", "the app is not signed with its bundle identifier")
    if app_ents.get(MICROPHONE) is not True:
        refuse("entitlements", "the app is missing the microphone entitlement")
    facts.update(app=real, machos=machos, items=items, signed=signed,
                 architectures=sorted({s["arch"] for s in machos[main_executable(real)]}))
    return facts


def signing_identity(tools, app, work):
    prefix = work / "certificate"
    call(tools, [CODESIGN, "-d", f"--extract-certificates={prefix}", app], "identity")
    leaf = Path(f"{prefix}0")
    try:
        if not leaf.is_file() or not Path(f"{prefix}1").is_file():
            refuse("identity", "could not read the signing certificate chain")
        return hashlib.sha1(leaf.read_bytes()).hexdigest().upper()
    finally:
        for path in work.glob("certificate[0-9]"):
            path.unlink()


def copy_tree(tools, source, target):
    call(tools, [DITTO, *COPY, source, target], "copy")


def reseal(tools, facts, app, identity):
    app = Path(os.path.realpath(app))
    original = {Path(os.path.relpath(p, facts["app"])): (sig, ents) for p, sig, ents in facts["signed"]}
    for path in facts["items"]:
        rel = Path(os.path.relpath(path, facts["app"]))
        call(tools, [CODESIGN, "--force", "--timestamp", "--options", "runtime", PRESERVE, "--sign", identity, app / rel], "sign")
    call(tools, [CODESIGN, "--verify", "--strict", "--deep", app], "signature")
    _, items = inventory(app)
    if [Path(os.path.relpath(p, app)) for p in items] != list(original):
        refuse("signature", "the copied bundle holds different code")
    for path, sig, ents in code_signatures(tools, items, timestamped=True):
        before, before_ents = original[Path(os.path.relpath(path, app))]
        for key in ("identifier", "team", "requirement", "flags"):
            if sig[key] != before[key]:
                refuse("identity", f"re-signing changed the {key} of {tools.show(path)}")
        if ents != before_ents:
            refuse("identity", f"re-signing changed the entitlements of {tools.show(path)}")


def notarize(tools, archive, profile, evidence, label):
    result = tools.run([XCRUN, "notarytool", "submit", archive, "--keychain-profile", profile,
                        "--wait", "--timeout", "2h", "--output-format", "json"])
    try:
        data = json.loads(result.stdout or "")
    except ValueError:
        data = None
    if not isinstance(data, dict):
        refuse("notarization", f"{label}: notarytool gave no result (exit {result.returncode})")
    (evidence / f"{label}-submit.json").write_text(json.dumps(data, indent=2, sort_keys=True) + "\n")
    submission = data.get("id")
    if isinstance(submission, str) and SUBMISSION.fullmatch(submission):
        tools.run([XCRUN, "notarytool", "log", submission, "--keychain-profile", profile, evidence / f"{label}-log.json"])
    if data.get("status") != "Accepted":
        refuse("notarization", f"{label} was {data.get('status')!r}; read {label}-log.json in the private evidence folder")
    issues = notary_issues(evidence / f"{label}-log.json")
    if issues:
        print(f"    notary reported {issues} warning(s) for {label}; see {label}-log.json")


def notary_issues(path):
    try:
        log = json.loads(path.read_text())
    except (OSError, ValueError):
        return 0
    issues = log.get("issues") if isinstance(log, dict) else None
    return len(issues) if isinstance(issues, list) else 0


def staple(tools, path):
    call(tools, [XCRUN, "stapler", "staple", "-q", path], "staple")
    call(tools, [XCRUN, "stapler", "validate", "-q", path], "staple")


def assess(tools, path, kind):
    if kind == "app":
        argv = [SPCTL, "--assess", "--type", "execute", "--verbose=2", path]
    else:
        argv = [SPCTL, "--assess", "--type", "open", "--context", "context:primary-signature", "--verbose=2", path]
    result = tools.run(argv)
    text = (result.stdout or "") + (result.stderr or "")
    if result.returncode != 0 or ": accepted" not in text or "source=Notarized Developer ID" not in text:
        refuse("gatekeeper", f"Gatekeeper does not accept the {kind} as notarized Developer ID software")


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as stream:
        for chunk in iter(lambda: stream.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def tree_digest(root):
    digest = hashlib.sha256()
    for folder, dirs, files in os.walk(root, followlinks=False):
        dirs.sort()
        for name in sorted(dirs + files):
            path = Path(folder) / name
            rel = os.path.relpath(path, root)
            mode = os.lstat(path).st_mode
            if stat.S_ISLNK(mode):
                entry = f"L {rel} {os.readlink(path)}"
            elif stat.S_ISDIR(mode):
                entry = f"D {rel}"
            else:
                entry = f"F {rel} {stat.S_IMODE(mode) & 0o111:o} {sha256(path)}"
            digest.update(entry.encode() + b"\n")
    return digest.hexdigest()


def names(version):
    return f"Recall-{version}.dmg", f"updates/Recall-{version}.zip"


def write_release(stage, facts, app_sig):
    dmg, zipped = names(facts["version"])
    files = [{"name": dmg, "kind": "dmg"}, {"name": zipped, "kind": "update-zip"}]
    for item in files:
        item.update(bytes=(stage / item["name"]).stat().st_size, sha256=sha256(stage / item["name"]))
    manifest = {
        "format": 1, "version": facts["version"], "build": facts["build"], "revision": facts["info"]["RecallRevision"],
        "schema": facts["schema"], "minimumSystemVersion": facts["minimum"], "architectures": facts["architectures"],
        "bundleIdentifier": BUNDLE_ID, "teamIdentifier": app_sig["team"], "designatedRequirement": app_sig["requirement"],
        "cdhash": app_sig["cdhash"], "files": files, "notarized": True, "stapled": True,
        "driveSignIn": facts["drive"], "sparkle": facts["sparkle"],
    }
    (stage / "release.json").write_text(json.dumps(manifest, indent=2) + "\n")
    (stage / "SHA256SUMS").write_text("".join(f"{f['sha256']}  {f['name']}\n" for f in files))
    return manifest


def load_manifest(path):
    if path.is_symlink() or not path.is_file() or path.stat().st_size > 65536:
        refuse("manifest", "release.json is missing or too large")
    try:
        data = json.loads(path.read_text())
    except (OSError, ValueError):
        refuse("manifest", "release.json is not valid JSON")
    if not isinstance(data, dict) or tuple(data) != MANIFEST_KEYS or data["format"] != 1:
        refuse("manifest", "release.json does not have the expected fields")
    version_tuple(data["version"], "manifest")
    version_tuple(data["build"], "manifest")
    if not REVISION.fullmatch(str(data["revision"])) or not TEAM.fullmatch(str(data["teamIdentifier"])):
        refuse("manifest", "release.json has an invalid revision or team")
    if data["bundleIdentifier"] != BUNDLE_ID or not re.fullmatch(r"[0-9a-f]{40}", str(data["cdhash"])):
        refuse("manifest", "release.json names another app or an invalid cdhash")
    if data["sparkle"] is not True:
        refuse("manifest", "release.json describes a release without the signed update feed")
    if type(data["schema"]) is not int or data["schema"] != UPDATE_SCHEMA:
        refuse("manifest", f"release.json is not a schema {UPDATE_SCHEMA} release")
    expected = list(names(data["version"]))
    files = data["files"]
    if not isinstance(files, list) or [f.get("name") for f in files if isinstance(f, dict)] != expected:
        refuse("manifest", "release.json lists unexpected files")
    for item, kind in zip(files, ("dmg", "update-zip")):
        if (tuple(item) != ("name", "kind", "bytes", "sha256") or item["kind"] != kind or type(item["bytes"]) is not int
                or item["bytes"] <= 0 or not re.fullmatch(r"[0-9a-f]{64}", str(item["sha256"]))):
            refuse("manifest", "release.json has an invalid file entry")
    return data


def check_folder(folder, manifest):
    expected = {"release.json", "SHA256SUMS", "updates", *(f["name"] for f in manifest["files"])}
    found = set()
    for path in folder.rglob("*"):
        rel = path.relative_to(folder).as_posix()
        if path.is_symlink():
            refuse("contents", f"{rel} is a link")
        found.add(rel)
    if found != expected:
        refuse("contents", "the release folder holds unexpected or missing files")
    sums = "".join(f"{f['sha256']}  {f['name']}\n" for f in manifest["files"])
    if (folder / "SHA256SUMS").read_text() != sums:
        refuse("checksums", "SHA256SUMS does not match release.json")
    for item in manifest["files"]:
        path = folder / item["name"]
        if path.stat().st_size != item["bytes"] or sha256(path) != item["sha256"]:
            refuse("checksums", f"{item['name']} does not match its published checksum")


def check_shipped_app(tools, app, manifest, drive_allowed):
    app = Path(os.path.realpath(app))
    facts = bundle_facts(app, manifest["revision"], drive_allowed)
    for key in ("version", "build", "schema"):
        if facts[key] != manifest[key]:
            refuse("manifest", f"the shipped app's {key} differs from release.json")
    if facts["minimum"] != manifest["minimumSystemVersion"] or facts["drive"] != manifest["driveSignIn"] or facts["sparkle"] != manifest["sparkle"]:
        refuse("manifest", "the shipped app's settings differ from release.json")
    machos, items = inventory(app)
    check_machos(tools, machos, version_tuple(facts["minimum"], "minimum-os"))
    if sorted({s["arch"] for s in machos[main_executable(app)]}) != manifest["architectures"]:
        refuse("manifest", "the shipped app's architectures differ from release.json")
    check_private_paths(tools, app)
    call(tools, [CODESIGN, "--verify", "--strict", "--deep", app], "signature")
    call(tools, [CODESIGN, "--verify", "--strict", "-R", "=notarized", "--check-notarization", app], "notarization")
    signed = code_signatures(tools, items, timestamped=True)
    for _, sig, _ in signed:
        if sig["team"] != manifest["teamIdentifier"]:
            refuse("team", "shipped code is signed by another team")
    app_sig, app_ents = signed[-1][1], signed[-1][2]
    if (app_sig["identifier"], app_sig["requirement"], app_sig["cdhash"]) != (BUNDLE_ID, manifest["designatedRequirement"], manifest["cdhash"]):
        refuse("identity", "the shipped app's identity differs from release.json")
    if app_ents.get(MICROPHONE) is not True:
        refuse("entitlements", "the shipped app is missing the microphone entitlement")
    call(tools, [XCRUN, "stapler", "validate", "-q", app], "staple")
    assess(tools, app, "app")


def volume_name(version):
    return f"Recall {version}"


def draw_window(tools, folder, version):
    folder.mkdir()
    try:
        settings = disk_image.finder_settings(volume_name(version))
    except ValueError as error:
        refuse("install-window", str(error))
    call(tools, [XCRUN, "swift", WINDOW_PICTURE, folder / disk_image.PICTURE], "install-window")
    (folder / disk_image.SETTINGS).write_bytes(settings)
    check_window_files(tools, folder, version)


def check_window_files(tools, root, version):
    hidden = sorted(p.name for p in root.iterdir() if p.name.startswith("."))
    if hidden != sorted((disk_image.SETTINGS, disk_image.PICTURE)):
        refuse("disk-image", "the disk image must hide only its window picture and its Finder settings")
    for name in hidden:
        if not stat.S_ISREG((root / name).lstat().st_mode):
            refuse("disk-image", f"{name} in the disk image must be an ordinary file")
    if (root / disk_image.SETTINGS).read_bytes() != disk_image.finder_settings(volume_name(version)):
        refuse("disk-image", "the Finder settings in the disk image are not the ones this script writes")
    picture = (root / disk_image.PICTURE).read_bytes()
    if picture[:4] not in (b"MM\0*", b"II*\0"):
        refuse("disk-image", "the window picture in the disk image is not a TIFF")
    account = Path(str(tools.home)).name
    for private in ("/Users/", "/private/", "/var/folders/", f"/{account}/"):
        if any(private.encode(code) in picture for code in ("utf-8", "utf-16-be", "utf-16-le")):
            refuse("builder-path", "the window picture in the disk image contains a path from the Mac that built it")


def mounted(tools, dmg, mount):
    mount.mkdir()
    call(tools, [HDIUTIL, "attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount, dmg], "disk-image")


def detach(tools, mount):
    if tools.run([HDIUTIL, "detach", mount]).returncode != 0:
        tools.run([HDIUTIL, "detach", "-force", mount])


def verify_release(tools, folder, work, drive_allowed=None):
    manifest = load_manifest(folder / "release.json")
    check_folder(folder, manifest)
    drive = manifest["driveSignIn"] if drive_allowed is None else drive_allowed
    dmg_name, zip_name = names(manifest["version"])
    dmg = folder / dmg_name
    call(tools, [HDIUTIL, "verify", dmg], "disk-image")
    call(tools, [CODESIGN, "--verify", "--strict", dmg], "signature")
    sig = signature(tools, dmg)
    if sig["adhoc"] or not sig["authorities"] or not sig["authorities"][0].startswith(DEVELOPER_ID) or not sig["timestamp"]:
        refuse("signature", "the disk image is not signed with a timestamped Developer ID Application certificate")
    if sig["team"] != manifest["teamIdentifier"]:
        refuse("team", "the disk image is signed by another team")
    call(tools, [XCRUN, "stapler", "validate", "-q", dmg], "staple")
    assess(tools, dmg, "disk image")
    unzipped = work / "unzipped"
    unzipped.mkdir()
    call(tools, [DITTO, "-x", "-k", folder / zip_name, unzipped], "update-zip")
    if sorted(p.name for p in unzipped.iterdir()) != ["Recall.app"]:
        refuse("update-zip", "the update archive must hold only Recall.app")
    check_shipped_app(tools, unzipped / "Recall.app", manifest, drive)
    mount = work / "mount"
    mounted(tools, dmg, mount)
    try:
        visible = sorted(p.name for p in mount.iterdir() if not p.name.startswith("."))
        link = mount / "Applications"
        if visible != ["Applications", "Recall.app"] or not link.is_symlink() or os.readlink(link) != "/Applications":
            refuse("disk-image", "the disk image must hold Recall.app and an Applications link only")
        check_window_files(tools, mount, manifest["version"])
        if tree_digest(mount / "Recall.app") != tree_digest(unzipped / "Recall.app"):
            refuse("disk-image", "the disk image and the update archive hold different apps")
    finally:
        detach(tools, mount)
    return manifest


def check_previous(path, current):
    previous = load_manifest(path)
    if (previous["bundleIdentifier"], previous["teamIdentifier"], previous["designatedRequirement"]) != (BUNDLE_ID, current["teamIdentifier"], current["designatedRequirement"]):
        refuse("continuity", "the signing identity or designated requirement differs from the previous release")
    if previous["schema"] != current["schema"]:
        refuse("continuity", f"schema {current['schema']} differs from the previous release's {previous['schema']}")
    for key in ("build", "version"):
        if version_tuple(current[key], "version") <= version_tuple(previous[key], "version"):
            refuse("continuity", f"{key} {current[key]} must be higher than the previous release's {previous[key]}")
    if previous["revision"] == current["revision"]:
        refuse("continuity", "this revision was already released")


def sequence_args(tools, args):
    if args.first_release == bool(args.previous):
        refuse("usage", "pass --previous <last release>/release.json, or --first-release only for the very first signed release")
    if args.previous:
        path = Path(args.previous).absolute()
        return path / "release.json" if path.is_dir() and not path.is_symlink() else path
    return None


def release(tools, args):
    out = Path(args.out).absolute()
    if out.exists() or out.is_symlink():
        refuse("output", f"{tools.show(out)} already exists; choose a new folder")
    if not out.parent.is_dir():
        refuse("output", f"{tools.show(out.parent)} does not exist")
    if not PROFILE.fullmatch(args.notary_profile):
        refuse("usage", "--notary-profile must name an existing notarytool keychain profile")
    previous = sequence_args(tools, args)
    print("==> Checking the signed build")
    facts = preflight(tools, Path(args.app).absolute(), args.revision, args.publish_drive_client)
    if args.practice:
        print("==> PRACTICE: not checked against scripts/release-values.sh, never publish this")
    else:
        check_release_values(facts)
    input_sig = facts["signed"][-1][1]
    if args.cdhash and args.cdhash.lower() != input_sig["cdhash"]:
        refuse("cdhash", f"the build's cdhash is {input_sig['cdhash']}, not the reviewed {args.cdhash.lower()}")
    if not args.resign:
        for path, sig, _ in facts["signed"]:
            if not sig["timestamp"]:
                refuse("timestamp", f"{tools.show(path)} has no secure timestamp. Build with RECALL_SHIPPING=1, or pass --resign to re-sign a copy")
    if previous:
        check_previous(previous, {"teamIdentifier": input_sig["team"], "designatedRequirement": input_sig["requirement"],
                                  "schema": facts["schema"], "build": facts["build"], "version": facts["version"],
                                  "revision": facts["info"]["RecallRevision"]})
    work = Path(tempfile.mkdtemp(prefix="recall-distribute-"))
    evidence = work / "evidence"
    evidence.mkdir()
    stage = Path(tempfile.mkdtemp(prefix=f".{out.name}.", dir=out.parent))
    done = False
    try:
        app = work / "sign" / "Recall.app"
        app.parent.mkdir()
        copy_tree(tools, facts["app"], app)
        identity = signing_identity(tools, facts["app"], work)
        if args.resign:
            print("==> Re-signing a copy with a secure timestamp")
            reseal(tools, facts, app, identity)
        elif signature(tools, app)["cdhash"] != input_sig["cdhash"]:
            refuse("copy", "the copied app differs from the signed build")
        print("==> Drawing the download window")
        draw_window(tools, work / "window", facts["version"])
        print("==> Notarizing the app")
        (work / "notary").mkdir()
        submission = work / "notary" / "Recall.zip"
        call(tools, [DITTO, "-c", "-k", "--sequesterRsrc", "--keepParent", app, submission], "archive")
        notarize(tools, submission, args.notary_profile, evidence, "app")
        staple(tools, app)
        print("==> Building the disk image")
        dmg_name, zip_name = names(facts["version"])
        content = work / "dmg"
        content.mkdir()
        copy_tree(tools, app, content / "Recall.app")
        os.symlink("/Applications", content / "Applications")
        for name in (disk_image.PICTURE, disk_image.SETTINGS):
            shutil.copyfile(work / "window" / name, content / name)
        dmg = stage / dmg_name
        call(tools, [HDIUTIL, "create", "-volname", volume_name(facts["version"]), "-srcfolder", content,
                     "-fs", "HFS+", "-format", "UDZO", "-imagekey", "zlib-level=9", dmg], "disk-image")
        call(tools, [CODESIGN, "--force", "--timestamp", "--sign", identity, dmg], "sign")
        print("==> Notarizing the disk image")
        notarize(tools, dmg, args.notary_profile, evidence, "dmg")
        staple(tools, dmg)
        (stage / "updates").mkdir()
        call(tools, [DITTO, "-c", "-k", "--sequesterRsrc", "--keepParent", app, stage / zip_name], "archive")
        app_sig = signature(tools, app)
        if not args.resign and app_sig["cdhash"] != input_sig["cdhash"]:
            refuse("copy", "the shipped app differs from the signed build")
        write_release(stage, facts, app_sig)
        print("==> Verifying the release")
        check = work / "verify"
        check.mkdir()
        manifest = verify_release(tools, stage, check, args.publish_drive_client)
        os.rename(stage, out)
        done = True
    finally:
        if not done:
            shutil.rmtree(stage, ignore_errors=True)
        for name in ("sign", "window", "notary", "dmg", "verify", "certificate0", "certificate1", "certificate2"):
            target = work / name
            if target.is_dir():
                shutil.rmtree(target, ignore_errors=True)
            elif target.exists():
                target.unlink()
    print("")
    print(f"Released Recall {manifest['version']} (build {manifest['build']}) to {tools.show(out)}")
    for item in manifest["files"]:
        print(f"  {item['sha256']}  {item['name']}")
    print(f"Private notary evidence: {tools.show(evidence)}")
    return 0


def run_verify(tools, args):
    work = Path(tempfile.mkdtemp(prefix="recall-verify-release-"))
    try:
        manifest = verify_release(tools, Path(args.folder).absolute(), work)
    finally:
        shutil.rmtree(work, ignore_errors=True)
    print(f"Verified Recall {manifest['version']} (build {manifest['build']}, revision {manifest['revision'][:12]})")
    return 0


def run_sequence(tools, args):
    previous = sequence_args(tools, args)
    folder = Path(args.folder).absolute()
    manifest = load_manifest(folder / "release.json")
    check_folder(folder, manifest)
    if previous:
        check_previous(previous, manifest)
        print(f"Recall {manifest['version']} (build {manifest['build']}, schema {manifest['schema']}) follows the previous release")
    else:
        print(f"Recall {manifest['version']} (build {manifest['build']}, schema {manifest['schema']}) is the first signed release")
    return 0


def run_preflight(tools, args):
    facts = preflight(tools, Path(args.app).absolute(), args.revision, args.publish_drive_client)
    print(f"Ready to distribute Recall {facts['version']} (build {facts['build']}): "
          f"{len(facts['items'])} signed items, team {facts['signed'][-1][1]['team']}, macOS {facts['minimum']}+, "
          f"{'/'.join(facts['architectures'])}")
    if all(sig["timestamp"] for _, sig, _ in facts["signed"]):
        print("Every item has a secure timestamp. The release ships these exact signatures.")
    else:
        print("Some items have no secure timestamp. Rebuild with RECALL_SHIPPING=1, or release with --resign.")
    return 0


def parser():
    top = argparse.ArgumentParser(prog="distribute.py", description="Build a notarized Recall download from a Developer ID signed Recall.app.")
    sub = top.add_subparsers(dest="command", required=True)
    for name in ("preflight", "release"):
        command = sub.add_parser(name)
        command.add_argument("--app", required=True)
        command.add_argument("--revision", required=True)
        command.add_argument("--publish-drive-client", action="store_true")
        if name == "release":
            command.add_argument("--notary-profile", required=True)
            command.add_argument("--out", required=True)
            add_sequence(command)
            command.add_argument("--cdhash")
            command.add_argument("--resign", action="store_true")
            command.add_argument("--practice", action="store_true")
    check = sub.add_parser("verify")
    check.add_argument("folder")
    follows = sub.add_parser("sequence")
    follows.add_argument("folder")
    add_sequence(follows)
    return top


def add_sequence(command):
    group = command.add_mutually_exclusive_group()
    group.add_argument("--previous")
    group.add_argument("--first-release", action="store_true")


def main(argv=None, tools=None):
    args = parser().parse_args(argv)
    tools = tools or Tools(Path.home())
    try:
        if args.command == "release":
            return release(tools, args)
        if args.command == "verify":
            return run_verify(tools, args)
        if args.command == "sequence":
            return run_sequence(tools, args)
        return run_preflight(tools, args)
    except Refusal as error:
        print(f"error: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
