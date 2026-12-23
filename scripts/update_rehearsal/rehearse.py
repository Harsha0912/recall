import fcntl
import functools
import glob
import hashlib
import http.server
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import signal
import struct
import subprocess
import sys
import threading
import time

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
HOME = Path.home()
BUNDLE = "io.github.harsha0912.recall"
APP = Path("/Applications/Recall.app")
DATA = HOME / "Library/Application Support/Recall"
CACHE = HOME / "Library/Caches" / BUNDLE
PASSWORD = "rehearsal"
PORT = 8443
REAL = "https://github.com/Harsha0912/recall/releases/latest/download/appcast.xml"
PRIVATE = f"https://updates.practice.test:{PORT}"
OLD, BROKEN_NEW, GOOD_NEW = "1.0.1", "1.0.2", "1.0.3"
NEW = BROKEN_NEW


def run(*argv, check=True, timeout=120, **kw):
    r = subprocess.run([str(a) for a in argv], capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL, **kw)
    if check and r.returncode:
        raise SystemExit(f"FAILED {' '.join(str(a) for a in argv)[:200]}\n{(r.stdout + r.stderr)[-1500:]}")
    return r


def guard():
    if os.environ.get("RECALL_THROWAWAY_MAC") != "1" or os.environ.get("USER") != "runner":
        raise SystemExit("This replaces Recall and its history. It only runs on a throwaway cloud Mac.")
    for path in (APP, HOME / "Applications/Recall.app", DATA, HOME / "Recall"):
        if path.exists():
            raise SystemExit(f"{path} exists. Refusing to run.")


def edit(path, old, new):
    text = (ROOT / path).read_text()
    if text.count(old) != 1:
        raise SystemExit(f"cannot patch {path}")
    (ROOT / path).write_text(text.replace(old, new))


def build(work):
    edit("Sources/RecallCore/RecallVersion.swift", 'public static let current = "1.0.1"',
         'public static let current =\n        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.1"')
    path = ROOT / "Sources/RecallCore/RecallVersion.swift"
    path.write_text("import Foundation\n\n" + path.read_text())
    edit("Sources/RecallKit/SignedUpdateIdentity.swift", "        check(\n            bundle: bundle,\n            inspect: { try UpdateIdentity().inspect(bundle: $0) },\n            developerID: satisfiesDeveloperID\n        )",
         '        .eligible(team: "REHEARSAL0")')
    edit("Sources/RecallCLI/RecallCommand.swift", "            VersionCommand.self,\n", "            VersionCommand.self,\n            RehearsalCommand.self,\n")
    edit("scripts/build-app.sh", "check_release_values Sources/RecallCore/RecallVersion.swift\n", "")
    shutil.copy(HERE / "Seed.swift", ROOT / "Sources/RecallCLI/RehearsalCommand.swift")
    git = ["git", "-C", ROOT, "-c", "user.name=Rehearsal", "-c", "user.email=rehearsal@recall.invalid"]
    run(*git, "add", "-A")
    run(*git, "commit", "-qm", "Throwaway rehearsal build")
    began = time.time()
    run("swift", "build", "--disable-keychain", "-c", "release", "--product", "recall", "--package-path", ROOT, timeout=2400)
    run("swift", "build", "--disable-keychain", "-c", "release", "--product", "RecallApp", "--package-path", ROOT, timeout=2400)
    run(ROOT / "scripts/build-app.sh", timeout=1200, env=dict(os.environ, RECALL_SIGN_IDENTITY="-"))
    say("size", mb=int(run("du", "-sm", ROOT / "build/Recall.app").stdout.split()[0]))
    say("built", seconds=round(time.time() - began))
    shutil.copytree(ROOT / "build/Recall.app", work / "base.app", symlinks=True)


def say(event, **facts):
    print(json.dumps({"event": event, **facts}), flush=True)


class Rig:
    def __init__(self, work):
        self.work = work
        self.server = None
        self.serve = work / "serve"
        self.serve.mkdir(exist_ok=True)
        self.keychain = work / "rehearsal.keychain-db"
        self.identities = {}
        self.public = self.node("public")

    def node(self, action, *rest, key="feed.pem"):
        return run("node", HERE / "keys.mjs", action, self.work / key, *rest).stdout.strip()

    def certificates(self):
        run("security", "create-keychain", "-p", PASSWORD, self.keychain)
        run("security", "set-keychain-settings", self.keychain)
        run("security", "unlock-keychain", "-p", PASSWORD, self.keychain)
        run("security", "list-keychains", "-d", "user", "-s", self.keychain, HOME / "Library/Keychains/login.keychain-db")
        run("security", "default-keychain", "-d", "user", "-s", self.keychain)
        for name in ("Rehearsal One", "Rehearsal Two"):
            stem = self.work / name.replace(" ", "")
            run("/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "30", "-subj", f"/CN={name}",
                "-addext", "keyUsage=critical,digitalSignature", "-addext", "extendedKeyUsage=critical,codeSigning",
                "-keyout", f"{stem}.key", "-out", f"{stem}.pem")
            run("/usr/bin/openssl", "pkcs12", "-export", "-inkey", f"{stem}.key", "-in", f"{stem}.pem", "-out", f"{stem}.p12", "-passout", "pass:x")
            run("security", "import", f"{stem}.p12", "-k", self.keychain, "-P", "x", "-T", "/usr/bin/codesign")
            found = run("security", "find-certificate", "-c", name, "-Z", self.keychain).stdout
            self.identities[name[-3:]] = re.search(r"SHA-1 hash: ([0-9A-F]{40})", found)[1]
        run("security", "set-key-partition-list", "-S", "apple-tool:,apple:,codesign:", "-s", "-k", PASSWORD, self.keychain)

    def make(self, name, version, signer="One", program=None, schema=10):
        app = self.work / name / "Recall.app"
        app.parent.mkdir()
        run("ditto", self.work / "base.app", app)
        plist = app / "Contents/Info.plist"
        info = plistlib.loads(plist.read_bytes())
        info.update(CFBundleVersion=version, CFBundleShortVersionString=version, SUFeedURL=REAL,
                    SUPublicEDKey=self.public, SUVerifyUpdateBeforeExtraction=True, SURequireSignedFeed=True,
                    SUEnableAutomaticChecks=False, SUAutomaticallyUpdate=False, SUAllowsAutomaticUpdates=True,
                    SUEnableSystemProfiling=False, SUScheduledCheckInterval=86400, SUSignedFeedFailureExpirationInterval=0,
                    RecallSchemaVersion=schema, RecallRevision=version.replace(".", "") * 10 + "a" * 10)
        plist.write_bytes(plistlib.dumps(info))
        if program:
            source = self.work / f"{name}.c"
            source.write_text(program)
            run("clang", "-arch", "arm64", "-mmacosx-version-min=14.0", "-o", app / "Contents/MacOS/RecallApp", source)
        identity = "-" if signer == "none" else self.identities[signer]
        sparkle = app / "Contents/Frameworks/Sparkle.framework"
        for path, extra in (
            (sparkle / "Versions/B/Autoupdate", ["--identifier", "org.sparkle-project.Sparkle.Autoupdate"]),
            (sparkle / "Versions/B/Updater.app", []), (sparkle, []), (app / "Contents/Frameworks/SQLCipher.framework", []),
            *((library, []) for library in (app / "Contents/Frameworks").glob("libswift*.dylib")),
            (app / "Contents/MacOS/recall", ["--identifier", BUNDLE]), (app, ["--identifier", BUNDLE]),
        ):
            run("codesign", "--force", "--timestamp=none", "--sign", identity, *extra, path)
        return app

    def publish(self, app, version, damage=None):
        archive = self.serve / f"Recall-{version}.zip"
        archive.unlink(missing_ok=True)
        run("ditto", "-c", "-k", "--keepParent", app, archive)
        signature = self.node("archive", archive, key="other.pem" if damage == "wrongkey" else "feed.pem")
        size = archive.stat().st_size
        if damage == "badzip":
            with open(archive, "r+b") as stream:
                stream.seek(size // 2)
                byte = stream.read(1)
                stream.seek(size // 2)
                stream.write(bytes([byte[0] ^ 1]))
        feed = self.serve / "appcast.xml"
        feed.write_text(
            '<?xml version="1.0" encoding="utf-8"?>\n<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">'
            f"<channel><title>Recall</title><item><title>{version}</title><sparkle:version>{version}</sparkle:version>"
            f"<sparkle:shortVersionString>{version}</sparkle:shortVersionString><sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>"
            f'<enclosure url="{PRIVATE}/{archive.name}" length="{size}" type="application/octet-stream" sparkle:edSignature="{signature}"/>'
            "</item></channel></rss>")
        self.node("feed", feed)
        if damage == "badfeed":
            feed.write_text(feed.read_text().replace("<title>Recall</title>", "<title>Recalls</title>"))

    def online(self):
        handler = functools.partial(Quiet, directory=str(self.serve))
        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", PORT), handler)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def offline(self):
        self.server.shutdown()
        self.server.server_close()
        self.server = None

    def allow_keys(self, *apps):
        hashes = ["apple-tool:"]
        for app in apps:
            for code in (app, app / "Contents/MacOS/recall"):
                hashes.append("cdhash:" + re.search(r"^CDHash=([0-9a-f]{40})", run("codesign", "-dv", "--verbose=4", code).stderr, re.M)[1])
        dump = run("security", "dump-keychain", self.keychain).stdout
        accounts = set()
        for item in dump.split("keychain: ")[1:]:
            if f'"svce"<blob>="{BUNDLE}"' in item:
                accounts.add(re.search(r'"acct"<blob>="([^"]+)"', item)[1])
        for account in accounts:
            run("security", "set-generic-password-partition-list", "-S", ",".join(hashes), "-a", account, "-s", BUNDLE, "-k", PASSWORD, self.keychain)
        return sorted(accounts)


class Quiet(http.server.SimpleHTTPRequestHandler):
    hits = []

    def log_message(self, form, *args):
        Quiet.hits.append(self.path)


def status():
    try:
        return json.loads((DATA / "app-status.json").read_text())
    except (OSError, ValueError):
        return {}


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except (OSError, TypeError):
        return False


def until(test, limit):
    end = time.time() + limit
    while time.time() < end:
        found = test()
        if found:
            return found
        time.sleep(0.5)
    return None


def installed():
    try:
        return plistlib.loads((APP / "Contents/Info.plist").read_bytes())["CFBundleVersion"]
    except OSError:
        return None


def processes():
    out = run("ps", "-axo", "pid=,command=").stdout
    return {int(l.split(None, 1)[0]): l.split(None, 1)[1] for l in out.splitlines()
            if re.search(r"/(RecallApp|Autoupdate|Updater)( |$)|/recall update-guard", l)}


def ready(skip=None):
    s = status()
    return s if s.get("pid") != skip and alive(s.get("pid")) and s.get("state") not in (None, "starting") else None


def cli(*argv, wait=60, check=False):
    return run(APP / "Contents/MacOS/recall", *argv, check=check, timeout=wait)


def keep():
    names = ["config.json", "control.json", "onboarding.json", "personal-remote-mcp.json", "server-token", "visual-registrations.json"]
    out = {n: (DATA / n).read_text() for n in names if (DATA / n).exists()}
    if "control.json" in out:
        state = json.loads(out["control.json"])
        out["control.json"] = json.dumps({k: state.get(k) for k in ("paused", "pausedUntil", "callMode")}, sort_keys=True)
    try:
        out["history"] = cli("rehearsal", wait=20).stdout.strip()
    except subprocess.TimeoutExpired:
        out["history"] = "timed out"
    prefs = run("defaults", "read", BUNDLE, check=False).stdout
    out["choice"] = " ".join(sorted(re.findall(r"SU(?:EnableAutomaticChecks|AutomaticallyUpdate) = \d", prefs)))
    return out


def stop():
    for _ in range(3):
        for pid in processes():
            try:
                os.kill(pid, signal.SIGKILL)
            except OSError:
                pass
        time.sleep(0.3)


def prepare(rig, old, new, paused=True, automatic=False, call=False, seed=None):
    stop()
    for path in (APP, DATA, CACHE):
        if path.exists():
            shutil.rmtree(path)
    run("defaults", "delete", BUNDLE, check=False)
    run("ditto", old, APP)
    DATA.mkdir(mode=0o700, parents=True)
    (DATA / "onboarding.json").write_text(json.dumps({"skipped": ["accessibility", "screenRecording", "microphone"]}))
    (DATA / "control.json").write_text(json.dumps({"paused": paused, "callMode": call}))
    (DATA / "personal-remote-mcp.json").write_text('{"generated":"pairing"}')
    os.chmod(DATA / "personal-remote-mcp.json", 0o600)
    if automatic:
        for name in ("SUEnableAutomaticChecks", "SUAutomaticallyUpdate"):
            run("defaults", "write", BUNDLE, name, "-bool", "true")
    if automatic:
        rig.offline()
    run("open", APP)
    if not until(ready, 40):
        raise SystemExit(f"Recall did not start: {status()} {processes()}")
    keys = rig.allow_keys(old, new)
    (seed or (lambda: cli("rehearsal", "--seed", "300", check=True)))()
    if automatic:
        stop()
        rig.online()
        run("defaults", "delete", BUNDLE, "SULastCheckTime", check=False)
        run("open", APP)
        until(ready, 40)
    return keys, keep()


def windows():
    script = 'tell application "System Events" to get value of static texts of windows of (every process whose name is "UserNotificationCenter" or name is "SecurityAgent")'
    return run("osascript", "-e", script, check=False, timeout=20).stdout.strip()[:700]


def way_back():
    try:
        return json.loads((DATA / "update-way-back/result.json").read_text())
    except (OSError, ValueError):
        return None


def crashes():
    folder = HOME / "Library/Logs/DiagnosticReports"
    return {f.name for f in folder.glob("*.ips") if f.name.startswith(("recall-", "RecallApp-"))}


def guard_log(began):
    since = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(began))
    out = run("log", "show", "--start", since, "--style", "compact", "--predicate",
              'process == "recall" AND category == "update-guard"', check=False).stdout
    return [l.split("] ", 1)[-1][:200] for l in out.splitlines() if "update guard" in l]


def outcome(name, before, began, old_pid, said="", **extra):
    if (DATA / "update-way-back").exists():
        until(lambda: any("is done" in l or "stopped" in l for l in guard_log(began)), 60)
    s = status()
    after = keep()
    facts = dict(
        case=name, installed=installed(), running=sorted({c.split()[0] for c in processes().values()}),
        restarted=bool(s.get("pid") and s["pid"] != old_pid and alive(s["pid"])), state=s.get("state"), message=(s.get("message") or "")[:160],
        lost=sorted(k for k in before if before[k] != after.get(k)), history=after["history"],
        whole=run("codesign", "--verify", "--deep", "--strict", APP, check=False).returncode == 0,
        seconds=round(time.time() - began), said=said[-900:], wayBack=sorted(os.listdir(DATA / "update-way-back")) if (DATA / "update-way-back").exists() else None,
        result=way_back(), windows=windows(), guardLog=guard_log(began),
        crashReports=sorted(n for n in crashes() if (HOME / "Library/Logs/DiagnosticReports" / n).stat().st_mtime >= began), **extra)
    say("case", **facts)
    return facts


def click(wait=100):
    try:
        r = cli("update-now", "--wait", str(wait), wait=wait + 30)
        return f"exit {r.returncode}: {r.stdout}{r.stderr}"
    except subprocess.TimeoutExpired:
        return "command timed out"


def helper():
    return subprocess.Popen([str(APP / "Contents/MacOS/recall"), "mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)


def ask(process, number, method, params=None):
    try:
        process.stdin.write(json.dumps({"jsonrpc": "2.0", "id": number, "method": method, "params": params or {}}) + "\n")
        process.stdin.flush()
        reply = []
        t = threading.Thread(target=lambda: reply.append(process.stdout.readline()), daemon=True)
        t.start()
        t.join(15)
        return bool(reply and json.loads(reply[0]).get("result"))
    except (OSError, ValueError):
        return False


def fill(leave):
    path = HOME / "filler"
    size, part = 0, 16 << 30
    with open(path, "wb") as stream:
        while part >= 1 << 20:
            if shutil.disk_usage("/").free - leave < part:
                part //= 2
                continue
            try:
                fcntl.fcntl(stream, 42, struct.pack("=IiqqQ", 4, 3, 0, part, 0))
                size += part
                os.ftruncate(stream.fileno(), size)
            except OSError:
                part //= 2
    return path


def case(rig, apps, name):
    old, new = apps["old"], apps["new"]
    target = {"crash": apps.get("crash"), "unsaved": apps.get("unsaved"), "hang": apps.get("hang"), "signer": apps.get("signer"), "quitstart": apps.get("signer"), "denied": apps.get("signer"), "schema": apps.get("schema")}.get(name, new)
    rig.publish(target, NEW, damage=name if name in ("badzip", "badfeed", "wrongkey") else None)
    automatic = name == "auto"
    keys, before = prepare(rig, old, target, paused=name != "click", automatic=automatic, call=name == "call")
    pid = status().get("pid")
    began = time.time()
    if name == "auto":
        until(lambda: installed() == NEW and ready(skip=pid), 150)
        return outcome(name, before, began, pid, keys=keys)
    if name == "click":
        process = helper()
        first = ask(process, 1, "initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "t", "version": "1"}})
        said = click()
        second = ask(process, 2, "tools/list")
        third = ask(process, 3, "tools/call", {"name": "search", "arguments": {"query": "harbor lanterns"}})
        during = [c for c in processes().values() if "update-guard" in c]
        until(lambda: not any("update-guard" in c for c in processes().values()), 45)
        process.kill()
        return outcome(name, before, began, pid, said, helper=[first, second, third], guardDuring=during)
    if name == "offline":
        rig.offline()
        said = click(40)
        rig.online()
        return outcome(name, before, began, pid, said)
    if name == "cancel":
        lines = []
        thread = threading.Thread(target=lambda: lines.append(click()))
        thread.start()
        until(lambda: (status().get("appUpdate") or {}).get("phase") in ("restarting", "waiting"), 60)
        canceled = cli("update-now", "--cancel").stdout
        thread.join()
        time.sleep(12)
        return outcome(name, before, began, pid, lines[0] + "\n--cancel: " + canceled)
    if name == "call":
        said = click(35)
        held = installed()
        state = json.loads((DATA / "control.json").read_text())
        state["callMode"] = False
        (DATA / "control.json").write_text(json.dumps(state))
        before["control.json"] = json.dumps({"callMode": False, "paused": True, "pausedUntil": None}, sort_keys=True)
        until(lambda: installed() == NEW and ready(skip=pid), 60)
        return outcome(name, before, began, pid, said, duringCall=held)
    if name == "full":
        filler = fill(120 * 1024 * 1024)
        free = shutil.disk_usage("/").free
        said = click(40)
        filler.unlink()
        return outcome(name, before, began, pid, said, freeMB=free >> 20)
    if name in ("crash", "hang", "signer", "schema"):
        said = click(60)
        guarded = (DATA / "update-way-back").exists()
        until(lambda: (DATA / "update-way-back/result.json").exists() and (name == "schema" or ready(skip=pid)), 420 if guarded and name != "signer" else 240 if guarded else 15)
        return outcome(name, before, began, pid, said, reports=len(glob.glob(str(HOME / "Library/Logs/DiagnosticReports/RecallApp*"))))
    if name == "dies":
        said = click(60)
        killed = []
        end = time.time() + 300
        while time.time() < end and not way_back():
            s = status()
            if installed() == NEW and s.get("databaseOpen") and s.get("pid") not in (None, pid, *killed) and alive(s["pid"]):
                time.sleep(2)
                os.kill(s["pid"], signal.SIGKILL)
                killed.append(s["pid"])
            time.sleep(0.2)
        until(lambda: installed() == OLD and ready(skip=pid), 60)
        return outcome(name, before, began, pid, said, killed=len(killed))
    if name == "unsaved":
        said = click(60)
        until(lambda: "Recall" in windows(), 240)
        time.sleep(20)
        return outcome(name, before, began, pid, said, open=[c for c in processes().values() if "RecallApp" in c])
    if name in ("quitstart", "denied"):
        threading.Thread(target=click, daemon=True).start()
        until(lambda: installed() == NEW and ready(skip=pid), 90)
        time.sleep(4)
        waiting = status().get("message")
        if name == "quitstart":
            cli("quit", "--app-only", wait=40)
            until(lambda: not any("RecallApp" in c for c in processes().values()), 30)
            run("killall", "SecurityAgent", check=False)
            time.sleep(60)
        else:
            import importlib.util
            spec = importlib.util.spec_from_file_location("newsigner", HERE / "newsigner.py")
            screen = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(screen)
            run("swiftc", HERE / "Words.swift", "-o", rig.work / "words", timeout=200)
            say("pressed", asked=screen.answer_all(rig.work, "Deny", 40))
            time.sleep(230)
        guards = [c for c in processes().values() if "update-guard" in c]
        return say("case", case=name, waiting=waiting, installed=installed(), running=sorted(processes().values()), state=status().get("state"),
                   message=status().get("message"), blocked=status().get("keychainBlocked"), result=way_back(), guards=len(guards), windows=windows())
    if name == "sleep":
        threading.Thread(target=click, daemon=True).start()
        until(lambda: (status().get("appUpdate") or {}).get("phase") == "restarting", 60)
        phases = []
        for change in ("sleep", "wake"):
            phases.append([change, installed(), (status().get("appUpdate") or {}).get("line"), bool(status().get("lifecycle")), (status().get("lifecycle") or {}).get("away")])
            run("pmset", "displaysleepnow" if change == "sleep" else "-g", check=False)
            if change == "wake":
                run("caffeinate", "-u", "-t", "2")
            time.sleep(15)
            phases.append([change, installed(), (status().get("appUpdate") or {}).get("line"), (status().get("message") or ""), (status().get("lifecycle") or {}).get("away")])
        until(lambda: installed() == NEW and ready(skip=pid), 60)
        return outcome(name, before, began, pid, phases=phases)
    if name in ("cutwait", "cutswap"):
        threading.Thread(target=click, daemon=True).start()
        if name == "cutwait":
            until(lambda: (status().get("appUpdate") or {}).get("phase") == "restarting", 60)
        else:
            until(lambda: not alive(pid) or installed() == NEW, 80)
        stop()
        cut = installed()
        whole = run("codesign", "--verify", "--deep", "--strict", APP, check=False).returncode == 0
        run("open", APP, check=False)
        up = until(ready, 40)
        first = outcome(name, before, began, pid, "", atCut=cut, wholeAtCut=whole, cameUp=bool(up))
        if installed() == OLD:
            pid = status().get("pid")
            said = click()
            outcome(name + "-again", before, time.time(), pid, said)
        return first
    return outcome(name, before, began, pid, click(60))


ABORT = "#include <stdlib.h>\nint main(void) { abort(); }\n"
def unsaved():
    place = hashlib.sha256(os.path.realpath(DATA).encode()).hexdigest()
    name = f"user.uid.{os.getuid()}.{BUNDLE}.unsaved-pause.{place}"
    return ('#include <notify.h>\n#include <stdlib.h>\n#include <unistd.h>\nint main(void) { int t; '
            f'if (notify_register_check("{name}", &t) || notify_set_state(t, 1)) return 7; sleep(3); abort(); }}\n')


BROKEN = {"unsaved": unsaved(), "schema": ABORT, "crash": ABORT, "hang": "#include <unistd.h>\nint main(void) { for (;;) sleep(60); }\n"}


def main(names):
    guard()
    work = Path("/private/tmp/recall-rehearsal")
    work.mkdir()
    build(work)
    rig = Rig(work)
    rig.certificates()
    apps = {"old": rig.make("old", OLD), "new": rig.make("new", NEW)}
    for name in names:
        if name in BROKEN:
            apps[name] = rig.make(name, NEW, program=BROKEN[name], schema=11 if name == "schema" else 10)
        if name in ("signer", "quitstart", "denied") and "signer" not in apps:
            apps["signer"] = rig.make("signer", NEW, signer="Two")
    rig.online()
    for name in names:
        try:
            case(rig, apps, name)
        except (SystemExit, Exception) as error:
            say("broken", case=name, error=str(error)[-900:], status=status(), processes=processes(), hits=Quiet.hits[-5:])
            if rig.server is None:
                rig.online()
    stop()


if __name__ == "__main__":
    main(sys.argv[1:])
