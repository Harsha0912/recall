import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import time

HERE = Path(__file__).resolve().parent
HOME = Path.home()
BUNDLE = "io.github.harsha0912.recall"
APP = Path("/Applications/Recall.app")
DATA = HOME / "Library/Application Support/Recall"
WORK = Path("/private/tmp/from-preview")
DMG = "https://github.com/Harsha0912/recall/releases/download/v1.0.0-rc.4/Recall-1.0.0-rc.4-arm64.dmg"
SHA = "c0c42afc66096be2b47efb366d76208ceca2aa476ea084ab08c9b3596f8f23f9"
PASSWORD = "rehearsal"
SAMPLES = {kind: f"org.example.sample-{kind}" for kind in ("plain", "hidden", "excluded")}
ASKERS = ("SecurityAgent", "UserNotificationCenter", "universalAccessAuthWarn", "CoreServicesUIAgent", "coreautha")
SERVICES = ("kTCCServiceAccessibility", "kTCCServiceScreenCapture", "kTCCServiceMicrophone")
new, shots = Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve()
questions, results, phase = [], [], "setup"


def run(*argv, check=True, timeout=120, **kw):
    r = subprocess.run([str(a) for a in argv], capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL, **kw)
    if check and r.returncode:
        raise SystemExit(f"FAILED {' '.join(map(str, argv))[:200]}\n{(r.stdout + r.stderr)[-1200:]}")
    return r


def step(name):
    global phase
    phase = name
    print(f"\n== {name} {time.strftime('%H:%M:%S')}", flush=True)


def check(name, good, detail=""):
    results.append((bool(good), f"{phase}: {name}"))
    print(f"{'ok  ' if good else 'FAIL'} {name}  {str(detail)[:500]}", flush=True)


def shot(name):
    shots.mkdir(parents=True, exist_ok=True)
    path = shots / f"{len(list(shots.glob('*.png'))):02d}-{name}.png"
    run("screencapture", "-x", path, check=False)
    return path


def words(path):
    lines = run(WORK / "words", path, check=False, timeout=60).stdout.splitlines()
    return [(float(a), float(b), c) for a, b, c in (l.split(" ", 2) for l in lines)]


def ui(*argv):
    try:
        return run(WORK / "ui", *argv, check=False, timeout=60).stdout
    except subprocess.TimeoutExpired:
        return "TIMED OUT"


def pid():
    found = run("pgrep", "-x", "RecallApp", check=False).stdout.split()
    return found[0] if found else None


def status():
    try:
        return json.loads((DATA / "app-status.json").read_text())
    except (OSError, ValueError):
        return {}


def facts():
    s = status()
    return {k: s.get(k) for k in ("version", "state", "message", "accessibilityTrusted", "screenRecording", "microphone", "databaseSchema", "databaseOpen", "keychainBlocked")}


def until(test, limit, pause=1):
    end = time.time() + limit
    while time.time() < end:
        found = test()
        if found:
            return found
        time.sleep(pause)
    return None


def press(seen, name):
    for x, y, text in seen:
        if text.strip() == name:
            at = "{%d, %d}" % (x * 1024, y * 768)
            run("osascript", "-e", f'tell application "System Events" to click at {at}', check=False, timeout=20)
            return True
    return False


def answer(keychain="Always Allow"):
    open_now = ui("windows")
    if not any(a in open_now for a in ASKERS):
        return False
    time.sleep(1)
    path = shot("question")
    seen = words(path)
    text = " / ".join(t for _, _, t in seen)
    asks_key = "keychain" in text.lower()
    button = keychain if asks_key else "Allow" if "bypass" in text else None
    if asks_key and keychain != "Deny":
        run("osascript", "-e", f'tell application "System Events" to keystroke "{PASSWORD}"', check=False, timeout=20)
        time.sleep(1)
    done = press(seen, button) if button else False
    questions.append((phase, button, done, text[:700]))
    print(f"QUESTION pressed={button} found={done} picture={path.name}\n     {text[:700]}", flush=True)
    time.sleep(2)
    return True


def settle(seconds, keychain="Always Allow"):
    end, count = time.time() + seconds, 0
    while time.time() < end and count < 8:
        count += answer(keychain)
        time.sleep(1)
    return count


def cli(*argv, limit=120):
    out = WORK / "cli.txt"
    with out.open("w") as file:
        child = subprocess.Popen([APP / "Contents/MacOS/recall", *map(str, argv)], stdout=file, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
        end = time.time() + limit
        while child.poll() is None and time.time() < end:
            time.sleep(1)
            if child.poll() is None:
                answer()
        if child.poll() is None:
            child.kill()
            child.wait()
            return "TIMED OUT " + out.read_text()[-300:]
    return out.read_text()


def search(word, kind="all"):
    text = cli("search", word, "--mode", "keyword", "--kind", kind, "--json")
    try:
        return json.loads(text[text.index("["):text.rindex("]") + 1])
    except ValueError:
        print("     search said", text[:300])
        return None


def panel(word, number, tries=1):
    for _ in range(tries):
        ui("pick", pid(), "Search Recall…")
        time.sleep(2)
        ui("type", pid(), word)
        found = until(lambda: number in ui("tree", pid()), 12)
        run("osascript", "-e", 'tell application "System Events" to key code 53', check=False, timeout=20)
        time.sleep(1)
        if found:
            return True
    return False


def show(kind, text, seconds=12):
    (WORK / f"{SAMPLES[kind]}.txt").write_text(text)
    run("open", WORK / f"{kind}.app")
    time.sleep(seconds)


def speak(name, text):
    run("say", "-o", WORK / f"{name}.aiff", text)
    run("afplay", WORK / f"{name}.aiff")
    time.sleep(6)


def start(keychain="Always Allow", seconds=15):
    run("osascript", "-e", f'tell application "Finder" to open (POSIX file "{APP}" as alias)', check=False)
    until(pid, 20)
    settle(seconds, keychain)
    print("    ", facts(), flush=True)


def leave():
    if "PICK none" in ui("pick", pid(), "Quit & Close AI Connections"):
        print("     no Quit & Close AI Connections, using Quit Recall")
        ui("pick", pid(), "Quit Recall")
    gone = until(lambda: pid() is None, 40)
    if not gone:
        shot("still-running")
        print("     still running:", ui("tree", pid())[:800])
        run("pkill", "-x", "RecallApp", check=False)
        time.sleep(3)
    return bool(gone)


def allow(app):
    rule = re.search(r"designated => (.*)", run("codesign", "-d", "-r-", app).stdout + run("codesign", "-d", "-r-", app).stderr).group(1)
    run("csreq", f"-r={rule}", "-b", WORK / "rule")
    blob = (WORK / "rule").read_bytes().hex()
    given = 0
    for db in (HOME / "Library/Application Support/com.apple.TCC/TCC.db", "/Library/Application Support/com.apple.TCC/TCC.db"):
        for service in SERVICES:
            sql = (f"CREATE TEMP TABLE t AS SELECT * FROM access WHERE client='/bin/bash' LIMIT 1; UPDATE t SET service='{service}', client='{BUNDLE}', "
                   f"client_type=0, csreq=X'{blob}', auth_value=2; INSERT OR REPLACE INTO access SELECT * FROM t; SELECT count(*) FROM t;")
            given += run("sudo", "sqlite3", db, sql, check=False).stdout.strip() == "1"
    run("sudo", "pkill", "-x", "tccd", check=False)
    time.sleep(3)
    print(f"     permissions tied to: {rule[:90]}  rows {given}")


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def media():
    return {p.name: digest(p) for p in DATA.rglob("*") if p.is_file() and re.search(r"\.(mp4|m4a)\.enc$", p.name)}


def files():
    out = {}
    for p in DATA.rglob("*"):
        if p.is_file():
            top = p.relative_to(DATA).parts[0]
            n, size = out.get(top, (0, 0))
            out[top] = (n + 1, size + p.stat().st_size)
    return out


def welcome():
    path = DATA / "onboarding.json"
    prefs = run("defaults", "export", BUNDLE, "-", check=False).stdout.encode()
    return json.loads(path.read_text()) if path.exists() else None, plistlib.loads(prefs) if prefs else {}


def databases():
    return sorted(str(p.relative_to(DATA)) for p in DATA.rglob("*") if p.is_file() and ".db" in p.name)


def rules():
    return {n: json.loads((DATA / n).read_text()) for n in ("config.json",)}, json.loads((DATA / "control.json").read_text())


TEXTS = {w: str(4100 + 37 * i) for i, w in enumerate(("marigold", "juniper", "walnut", "copper", "lagoon", "saffron"))}
SPOKEN = {"anchor": "The silver anchor part of the meeting. We talk about the silver anchor and then we stop.",
          "violin": "The wooden violin part of the meeting. We talk about the wooden violin and then we stop."}
HIDDEN, EXCLUDED = ("tangerine", "5511"), ("obsidian", "6622")


def collect(name):
    folder = WORK / name
    shutil.rmtree(folder, ignore_errors=True)
    folder.mkdir()
    out = {"text": {}, "picture": {}, "spoken": {}, "sound": {}}
    for word, number in TEXTS.items():
        rows = until(lambda: search(word, "screen"), 60, 5) or []
        out["text"][word] = sorted(r["id"] for r in rows if number in r["snippet"])
        png = folder / f"{word}.png"
        for row in out["text"][word][:3]:
            if not png.exists():
                cli("frame", "--moment", row, "--out", png)
        if png.exists():
            seen = " ".join(t for _, _, t in words(png)).lower()
            out["picture"][word] = word in seen and number in seen
    for word in SPOKEN:
        rows = until(lambda: search(word, "audio"), 240, 8) or []
        out["spoken"][word] = sorted((r["id"], r["snippet"]) for r in rows)
    for number in range(1, 40):
        m4a = folder / f"clip-{number}.m4a"
        said = cli("audio", "export", number, "--out", m4a)
        if not m4a.exists():
            if "no audio clip" not in said:
                print("     export said", said[:200])
            if number > 3:
                break
            continue
        wav = folder / f"clip-{number}.wav"
        plays = run("afconvert", "-f", "WAVE", "-d", "LEI16", m4a, wav, check=False).returncode == 0 and wav.stat().st_size > 20000
        out["sound"][str(number)] = (digest(m4a), plays)
    print("     found", json.dumps(out)[:1500])
    return out


def compare(before):
    after = collect("after")
    check("every text from RC4 is found, the same moments", all(set(before["text"][w]) <= set(after["text"][w]) for w in TEXTS) , {w: (len(before["text"][w]), len(after["text"][w])) for w in TEXTS})
    check("every picture RC4 showed opens and shows its words", all(after["picture"].get(w) for w, good in before["picture"].items() if good), after["picture"])
    check("every sound clip from RC4 is found, plays and is the same", all(after["sound"].get(k) == v for k, v in before["sound"].items()) , f"{len(before['sound'])} clips")
    check("the words of every spoken part from RC4 are found again", all(set(before["spoken"][w]) <= set(after["spoken"][w]) for w in SPOKEN), {w: len(after["spoken"][w]) for w in SPOKEN})
    check("a word that was never there is not found", search("quicksilver") == [])


def rules_hold(when):
    check(f"the hidden app stays hidden from AI apps {when}", search(HIDDEN[0]) == [])
    check(f"Recall's own search still finds the hidden app {when}", panel(*HIDDEN, tries=3))
    check(f"the excluded app was never recorded {when}", search(EXCLUDED[0]) == [] and not panel(*EXCLUDED))


def prove_questions_are_seen():
    run("security", "add-generic-password", "-a", "practice", "-s", "practice-question", "-w", "made-up", "-T", "", WORK / "practice.keychain-db")
    child = subprocess.Popen(["security", "find-generic-password", "-w", "-s", "practice-question"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    until(lambda: child.poll() is not None or answer("Allow"), 20)
    time.sleep(2)
    if child.poll() is None:
        child.kill()
        print(ui("windows")[:1500])
        shot("unseen")
        raise SystemExit("the script can't answer keychain questions here")
    check("the script can answer a keychain question", child.stdout.read().strip() == "made-up")
    questions.clear()


def main():
    if os.environ.get("GITHUB_ACTIONS") != "true" or os.environ.get("USER") != "runner":
        raise SystemExit("This replaces Recall and its history. It only runs on a throwaway GitHub Mac.")
    for path in (APP, HOME / "Applications/Recall.app", DATA, HOME / "Recall", WORK):
        if path.exists():
            raise SystemExit(f"{path} exists. Refusing to run.")
    WORK.mkdir()
    for name in ("ui", "words", "sample"):
        run("swiftc", "-O", HERE / f"{name}.swift", "-o", WORK / name, timeout=300)
    for kind, identifier in SAMPLES.items():
        contents = WORK / f"{kind}.app/Contents"
        (contents / "MacOS").mkdir(parents=True)
        shutil.copy(WORK / "sample", contents / "MacOS/sample")
        (contents / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": identifier, "CFBundleName": f"Sample {kind}", "CFBundleExecutable": "sample", "CFBundlePackageType": "APPL", "NSPrincipalClass": "NSApplication"}))
        run("codesign", "-f", "-s", "-", WORK / f"{kind}.app")
    print(run("sw_vers").stdout, ui("trust"))
    keychain = WORK / "practice.keychain-db"
    run("security", "create-keychain", "-p", PASSWORD, keychain)
    run("security", "set-keychain-settings", keychain)
    run("security", "unlock-keychain", "-p", PASSWORD, keychain)
    run("security", "list-keychains", "-d", "user", "-s", keychain, HOME / "Library/Keychains/login.keychain-db")
    run("security", "default-keychain", "-d", "user", "-s", keychain)
    prove_questions_are_seen()

    step("RC4 from its public download")
    run("curl", "-fsSL", "-o", WORK / "rc4.dmg", DMG, timeout=300)
    check("the download is the published one", digest(WORK / "rc4.dmg") == SHA)
    run("hdiutil", "attach", "-quiet", "-nobrowse", "-mountpoint", WORK / "disk", WORK / "rc4.dmg")
    run("ditto", WORK / "disk/Recall.app", APP)
    run("hdiutil", "detach", "-quiet", WORK / "disk")
    print("    ", {k: v for k, v in plistlib.loads((APP / "Contents/Info.plist").read_bytes()).items() if k in ("CFBundleShortVersionString", "CFBundleVersion", "RecallSchemaVersion", "RecallRevision")})
    allow(APP)
    start()
    shot("rc4-welcome")
    print(ui("press", pid(), "Start recording"), ui("press", pid(), "Done"))
    settle(6)
    leave()
    (DATA / "config.json").write_text(json.dumps({"excludedBundleIDs": [SAMPLES["excluded"]], "claudeHiddenBundleIDs": [SAMPLES["hidden"]]}))
    os.chmod(DATA / "config.json", 0o600)
    start()
    print("    ", cli("call-mode", "on").strip()[:200])

    step("Recording in RC4")
    for word, number in list(TEXTS.items())[:4]:
        show("plain", f"{word} lantern by the harbor {number}")
    show("hidden", f"{HIDDEN[0]} lantern by the harbor {HIDDEN[1]}")
    show("excluded", f"{EXCLUDED[0]} lantern by the harbor {EXCLUDED[1]}")
    show("plain", "a quiet page")
    for name, text in SPOKEN.items():
        speak(name, text)
    for word, number in list(TEXTS.items())[4:]:
        show("plain", f"{word} lantern by the harbor {number}")
    shot("rc4-recording")
    print("    ", facts(), [l[:160] for l in status().get("sources") or []])
    leave()
    start()
    before = collect("before")
    check("RC4 recorded every text", all(before["text"].values()))
    check("RC4 saved pictures", sum(before["picture"].values()) >= 3, before["picture"])
    check("RC4 saved both spoken parts", all(before["spoken"].values()) and before["sound"] and all(p for _, p in before["sound"].values()), before["spoken"])
    rules_hold("in RC4")
    print("    ", cli("pause").strip()[:200])
    time.sleep(3)
    settings, control = rules()
    check("RC4 is paused", control.get("paused") is True, control)
    check("RC4 quits from its menu", leave())
    kept, sizes, greeted, stored = media(), files(), welcome(), databases()
    print("     welcome record", greeted[0], "preferences", sorted(greeted[1]), "databases", stored)
    print("     files", sizes)
    shutil.copytree(DATA, WORK / "rc4-data", symlinks=True)

    step("Replaced by the new build, and Deny on the keychain question")
    shutil.rmtree(APP)
    run("ditto", new, APP)
    print("    ", {k: v for k, v in plistlib.loads((APP / "Contents/Info.plist").read_bytes()).items() if k in ("CFBundleShortVersionString", "CFBundleVersion", "RecallSchemaVersion", "RecallRevision")})
    asked = len(questions)
    start("Deny", 30)
    shot("after-deny")
    print(ui("tree", pid())[:2500])
    check("macOS asked about the keychain", any("keychain" in q[3].lower() and q[2] for q in questions[asked:]))
    check("after Deny the library stays closed", not status().get("databaseOpen"), facts())
    check("after Deny every recording is still there", all(media().get(k) == v for k, v in kept.items()), f"{len(kept)} files")
    leave()
    run("killall", "SecurityAgent", check=False)

    step("Opened again with Always Allow")
    start(seconds=40)
    shot("after-allow")
    print(ui("tree", pid())[:2500])
    check("the library opens", until(lambda: status().get("databaseOpen"), 60), facts())
    now = rules()
    check("the pause is kept", now[1].get("paused") is True, now[1])
    check("the hide rule and the excluded app are kept", all(now[0]["config.json"].get(k) == v for k, v in settings["config.json"].items()), now[0])
    print("     permissions before they are given again:", facts())
    after = welcome()
    check("the welcome record is kept", after[0] == greeted[0], (greeted[0], after[0]))
    lost = [k for k in greeted[1] if k not in after[1]]
    check("RC4's own preferences are kept", not lost, {"lost": lost, "changed": [k for k, v in greeted[1].items() if k in after[1] and after[1][k] != v], "new": sorted(set(after[1]) - set(greeted[1]))})
    extra = [n for n in databases() if n not in stored and not n.endswith(("-wal", "-shm", ".lock"))]
    check("no copy from before an upgrade appears", not extra, extra)
    leave()
    allow(APP)
    start(seconds=20)
    show("plain", "pelican lantern by the harbor 7733")
    compare(before)
    check("nothing is recorded while the kept pause is on", search("pelican") == [])
    rules_hold("after the update")
    check("no recording file from RC4 is missing or changed", all(media().get(k) == v for k, v in kept.items()), files())

    step("Recording goes on in the same history")
    print("    ", cli("resume").strip()[:200])
    settle(8)
    show("plain", "heron lantern by the harbor 8844", 12)
    show("excluded", "basalt lantern by the harbor 9955", 12)
    check("a new text is recorded and found", until(lambda: search("heron"), 60, 5))
    check("the excluded app is still left out", search("basalt") == [] and not panel("basalt", "9955"))
    old_media = set(media())
    speak("river", "The narrow river part of the meeting. We talk about the narrow river and then we stop.")
    show("plain", "a quiet page")
    check("new speech is recorded and found", until(lambda: search("river", "audio"), 240, 8))
    check("quits from its menu", leave())
    fresh = set(media()) - old_media
    check("new sound and new video are saved", any(".m4a" in n for n in fresh) and any(".mp4" in n for n in fresh), len(fresh))

    step("Second start")
    asked = len(questions)
    start(seconds=20)
    check("no keychain question any more", not any("keychain" in q[3].lower() for q in questions[asked:]))
    compare(before)
    rows = search("heron", "screen") or []
    check("the new text is still there", rows)
    png = WORK / "heron.png"
    for row in rows[:3]:
        if not png.exists():
            cli("frame", "--moment", row["id"], "--out", png)
    check("a new picture opens and shows its words", png.exists() and "8844" in " ".join(t for _, _, t in words(png)))
    shot("second-start")
    check("quits from its menu", leave())
    crashes = [p.name for p in (HOME / "Library/Logs/DiagnosticReports").glob("*") if p.name.lower().startswith("recall")]
    check("no crash reports", not crashes, crashes)


try:
    main()
except (SystemExit, Exception) as error:
    check("the check ran to its end", False, repr(error))
    shot("stopped")
print("\n== EVERY QUESTION FROM macOS")
for number, (when, button, done, text) in enumerate(questions, 1):
    print(f"{number}. {when} | pressed {button}, found {done}\n   {text}")
bad = [name for good, name in results if not good]
print(f"\n== {len(results) - len(bad)} of {len(results)} checks good")
for name in bad:
    print("FAIL", name)
print("PASSED" if not bad else "NOT PASSED")
sys.exit(bool(bad))
