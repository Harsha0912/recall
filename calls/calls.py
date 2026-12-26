import datetime, json, os, pathlib, random, re, subprocess, sys, threading, time, urllib.parse, urllib.request

work = pathlib.Path(sys.argv[1])
LABEL = sys.argv[2]
NOUNS = "lantern harbor copper orchard bicycle blanket window mountain pencil kitchen tiger garden violin hammer curtain island pepper wagon mirror engine ladder pillow river basket candle dragon feather guitar helmet jacket kettle lemon magnet needle onion parrot rocket saddle tunnel umbrella valley whistle yogurt zebra anchor button castle diamond elbow falcon giraffe hotel insect jungle koala lobster monkey circus walnut planet".split()
SHAPES = ["We put the {} next to the {} before lunch.", "Somebody left a {} and a {} in the office.", "The {} arrived today, but the {} is still missing.", "Please draw a {} beside the {} on the second page.", "The invoice says one {} and one {}."]
BUNDLES = {"meet": "com.google.Chrome", "meetbar": "com.google.Chrome", "teams": "com.microsoft.teams2", "teamsquit": "com.microsoft.teams2", "webex": "Cisco-Systems.Spark", "zoom": "us.zoom.xos"}
HANDS = str(work / "stand")
voices = work / "voices"
env = dict(os.environ, RECALL_CLOUD_JOB="1")


def say(*parts):
    print(*parts, flush=True)


def out(*args, limit=60, **more):
    try:
        r = subprocess.run(list(map(str, args)), stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=limit, **more)
        return (r.stdout + r.stderr).strip()
    except subprocess.TimeoutExpired:
        return "TIMED OUT"


def make_voices():
    voices.mkdir()
    for n in range(6):
        nouns, pick = NOUNS[n * 10:n * 10 + 10], random.Random(n)
        text = " ".join(pick.choice(SHAPES).format(nouns[i], nouns[i + 1]) for i in range(0, 10, 2))
        out("/usr/bin/say", "-v", ["Samantha", "Daniel", "Karen"][n % 3], "-o", voices / f"v{n}.aiff", text)
    say("VOICES", len(list(voices.glob("*.aiff"))))


def make_app(kind):
    app = work / kind / ("Call.app")
    for folder, name, bundle in ((app / "Contents", "Call", BUNDLES[kind]),) + (((app / "Contents/Frameworks/CptHost.app/Contents"), "CptHost", "us.zoom.CptHost"),) * (kind == "zoom"):
        (folder / "MacOS").mkdir(parents=True)
        (folder / "MacOS" / name).write_bytes((work / "stand").read_bytes())
        (folder / "MacOS" / name).chmod(0o755)
        import plistlib
        (folder / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": bundle, "CFBundleName": name, "CFBundleExecutable": name, "CFBundlePackageType": "APPL", "NSMicrophoneUsageDescription": "A made-up call."}))
    if kind == "zoom":
        out("/usr/bin/codesign", "-f", "-s", "-", app / "Contents/Frameworks/CptHost.app")
    out("/usr/bin/codesign", "-f", "-s", "-", app)
    return app


def join(kind, log):
    return subprocess.Popen([str(work / kind / "Call.app/Contents/MacOS/Call"), "join", kind, str(voices)], env=env, stdin=subprocess.DEVNULL, stdout=open(log, "w"), stderr=subprocess.STDOUT)


def leave(process):
    if process.poll() is None:
        process.terminate()
        try:
            process.wait(25)
        except subprocess.TimeoutExpired:
            process.kill()


def users(log):
    return subprocess.Popen([HANDS, "users"], env=env, stdin=subprocess.DEVNULL, stdout=open(log, "w"))


def check_stand_ins():
    good = True
    for kind in ("teams", "meet"):
        make_app(kind)
        watcher, call = users(work / "check.users"), join(kind, work / "check.call")
        time.sleep(7)
        leave(call)
        watcher.kill()
        seen = (work / "check.users").read_text()
        ok = any(BUNDLES[kind] in each and re.search(r"in[1-9] out[1-9]", each) for line in seen.splitlines() for each in line.split(" | "))
        good = good and ok
        say("STAND-IN", kind, "input and output open:", ok, "|", (work / "check.call").read_text().splitlines()[:1], "" if ok else seen[-300:])
        time.sleep(1)
    return good


def ask(path, port, data, **wanted):
    request = urllib.request.Request(f"http://127.0.0.1:{port}{path}?" + urllib.parse.urlencode(wanted), headers={"Authorization": "Bearer " + (data / "server-token").read_text().strip()})
    with urllib.request.urlopen(request, timeout=60) as reply:
        return json.loads(reply.read())


def when(text):
    return datetime.datetime.fromisoformat(text.replace("Z", "+00:00")).timestamp()


def stamp(moment):
    return datetime.datetime.fromtimestamp(moment, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def texts(value):
    if isinstance(value, dict):
        if isinstance(value.get("text"), str) and value.get("startedAt"):
            yield when(value["startedAt"]), value["text"]
        else:
            for each in value.values():
                yield from texts(each)
    elif isinstance(value, list):
        for each in value:
            yield from texts(each)


def transcript(port, data, since, until):
    found, at = {}, since
    for _ in range(100):
        page = ask("/v1/transcript", port, data, since=stamp(at), until=stamp(until), limit=200)
        for one in texts(page):
            found[one] = True
        if not page.get("hasMore"):
            break
        at = max(at + 1, when(page["nextSince"]))
    return sorted(found)


CALLS = (
    ("teams quiet", "teams", 90, None),
    ("teams beside the quitting program", "teams", 300, "quit"),
    ("teams beside another microphone", "teams", 95, "microphone"),
    ("meet quiet", "meet", 90, None),
    ("meet beside the quitting program", "meet", 300, "quit"),
)
INTERRUPTIONS = ((25, 2.5), (60, 9))


def side_app(name):
    import plistlib
    app = work / f"{name}.app/Contents"
    (app / "MacOS").mkdir(parents=True)
    (app / "MacOS" / name).write_bytes((work / "stand").read_bytes())
    (app / "MacOS" / name).chmod(0o755)
    (app / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": f"test.example.{name.lower()}", "CFBundleName": name, "CFBundleExecutable": name, "CFBundlePackageType": "APPL", "LSUIElement": True, "NSMicrophoneUsageDescription": "A made-up program."}))
    out("/usr/bin/codesign", "-f", "-s", "-", app.parent)
    return str(app / "MacOS" / name)


def score(name, found, call_log, first, last):
    pieces = []
    for line in call_log.read_text().splitlines():
        one = re.match(r"SAY (\d+) v(\d) true (\d+)", line)
        if not one:
            continue
        at, n, length = int(one[1]), int(one[2]), int(one[3])
        if at < first + 5 or at + length > last - 1:
            continue
        near = " ".join(text for start, text in found if at - 25 <= start <= at + length + 5).lower()
        pieces.append(sum(noun in near for noun in NOUNS[n * 10:n * 10 + 10]))
    say("RESULT", LABEL, name, "| key words kept", sum(pieces), "of", 10 * len(pieces), "| by piece", pieces)


def one_call(name, kind, length, beside, process, lines, sides):
    call_log = work / (name.replace(" ", "-") + ".call")
    call, began, first = join(kind, call_log), time.time(), None
    while kind == "meet" and first is None and time.time() < began + 45:
        if out(HANDS, "press", process.pid, "Take Notes", env=env).startswith("PRESSED Take Notes 0"):
            first = time.time()
        time.sleep(1)
    while time.time() < (first or began) + 30 and not any("system recording" in line for line in lines()):
        time.sleep(0.5)
    first = time.time()
    helpers = []
    if beside == "quit":
        helpers.append(subprocess.Popen([sides["Quitter"], "churn", str(call.pid), BUNDLES[kind], str(length), "4"], env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, text=True))
    waiting = list(INTERRUPTIONS) if beside == "microphone" else []
    on, looks, told = 0, 0, []
    while time.time() < first + length:
        if waiting and time.time() >= first + waiting[0][0]:
            helpers.append(subprocess.Popen([sides["Listener"], "microphone", str(waiting[0][1])], env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, text=True))
            say("   OTHER MICROPHONE at", round(time.time() - first, 1), "s for", waiting.pop(0)[1], "s")
        sound = any("system recording" in line for line in lines())
        if not told or told[-1][1] != sound:
            told.append((round(time.time() - first, 1), sound))
        looks, on = looks + 1, on + sound
        time.sleep(0.5)
    last, alive = time.time(), call.poll() is None
    leave(call)
    for helper in helpers:
        try:
            say("   ", (helper.communicate(timeout=20)[0] or "").strip())
        except subprocess.TimeoutExpired:
            helper.kill()
            say("    HELPER DID NOT END")
    say("CALL", LABEL, name, "| call app ran to the end", alive, "| call sound on in", on, "of", looks, "looks | changes", told[:20])
    time.sleep(20)
    return name, call_log, first, last


def app_log(process, began):
    minutes = int((time.time() - began) / 60) + 2
    logged = out("/usr/bin/log", "show", "--last", f"{minutes}m", "--style", "compact", "--predicate", f'processID == {process.pid} AND subsystem == "io.github.harsha0912.recall"', limit=180)
    for line in logged.splitlines():
        found = re.search(r"(call sound (ended|kept)|call app: ).*", line)
        if found:
            yield when_logged(line), found[0][:200]


def when_logged(line):
    try:
        return datetime.datetime.strptime(line[:23], "%Y-%m-%d %H:%M:%S.%f").timestamp()
    except ValueError:
        return 0


def run():
    app, data, bundle, port = work / "app/Recall.app", work / "data", "test.example.recall-quitting-calls", 48771
    data.mkdir(mode=0o700)
    build = out("/usr/sbin/sysctl", "-n", "kern.osversion")
    config = {"recordPrivateWindows": True, "server": {"enabled": True, "port": port}}
    for name, content in (("lock-check.json", {"build": build, "learnedAt": "2026-12-22T00:00:00Z"}), ("config.json", config), ("control.json", {"paused": False, "callMode": False, "visualRecordEnabled": False})):
        (data / name).write_text(json.dumps(content))
        (data / name).chmod(0o600)
    for kind in ("teams", "webex", "zoom", "meet"):
        out("/usr/bin/defaults", "write", bundle, f"meetingNotesPreference.{kind}", "always" if kind == "teams" else "ask")
    mine = dict(os.environ, RECALL_CLOUD_JOB="1", RECALL_DATA_DIR=str(data), RECALL_MODELS_DIR=str(work / "models"), RECALL_KEYCHAIN_SERVICE=bundle)
    process = subprocess.Popen([str(app / "Contents/MacOS/RecallApp")], env=mine, stdin=subprocess.DEVNULL, stdout=open(work / "app.log", "w"), stderr=subprocess.STDOUT)
    began = time.time()

    def status():
        try:
            return json.loads((data / "app-status.json").read_text())
        except (OSError, ValueError):
            return {}

    def lines():
        return [line.replace("\n", " ") for line in status().get("sources") or [] if line.startswith("Audio")]

    time.sleep(10)
    for title in ("Start recording", "Done"):
        say(" ", out(HANDS, "press", process.pid, title, env=env))
        time.sleep(3)
    for _ in range(60):
        if status().get("state") == "recording":
            break
        time.sleep(1)
    say("RECALL", LABEL, status().get("state"), str(status().get("message"))[:160], "|", lines())
    sides = {name: side_app(name) for name in ("Quitter", "Listener")}
    done = [one_call(*each, process, lines, sides) for each in CALLS]
    time.sleep(60)
    logged = list(app_log(process, began))
    for name, call_log, first, last in done:
        try:
            score(name, transcript(port, data, first - 10, last + 15), call_log, first, last)
        except Exception as error:
            say("NO WORDS READ", LABEL, name, repr(error)[:200])
        near = [(round(at - first, 1), text) for at, text in logged if first - 5 <= at <= last + 15]
        for at, text in near[:25]:
            say("   LOG", LABEL, name, at, text)
        say("   LOG LINES", LABEL, name, len(near))
    say("LAST", LABEL, lines(), "app still runs", process.poll() is None)
    out(app / "Contents/MacOS/recall", "quit", env=mine)
    time.sleep(5)
    if process.poll() is None:
        process.kill()


if __name__ == "__main__":
    if sys.argv[3] == "check":
        access = out(HANDS, "access", env=env)
        say(access)
        make_voices()
        ready = check_stand_ins()
        raise SystemExit(0 if ready and "accessibility true screen true" in access else 7)
    run()
