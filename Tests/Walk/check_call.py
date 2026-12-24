import datetime, json, os, pathlib, random, re, subprocess, sys, threading, time, urllib.parse, urllib.request

work = pathlib.Path(sys.argv[1])
NOUNS = "lantern harbor copper orchard bicycle blanket window mountain pencil kitchen tiger garden violin hammer curtain island pepper wagon mirror engine ladder pillow river basket candle dragon feather guitar helmet jacket kettle lemon magnet needle onion parrot rocket saddle tunnel umbrella valley whistle yogurt zebra anchor button castle diamond elbow falcon giraffe hotel insect jungle koala lobster monkey circus walnut planet".split()
SHAPES = ["We put the {} next to the {} before lunch.", "Somebody left a {} and a {} in the office.", "The {} arrived today, but the {} is still missing.", "Please draw a {} beside the {} on the second page.", "The invoice says one {} and one {}."]
BUNDLES = {"meet": "com.google.Chrome", "meetbar": "com.google.Chrome", "teams": "com.microsoft.teams2", "teamsquit": "com.microsoft.teams2", "webex": "Cisco-Systems.Spark", "zoom": "us.zoom.xos"}
HANDS = str(work / "hands")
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
        (folder / "MacOS" / name).write_bytes((work / "hands").read_bytes())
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



make_voices()
access = out(HANDS, "access", env=env)
say(access)
good = check_stand_ins()
call = join("teams", work / "hear.call")
time.sleep(5)
heard = out(HANDS, "hear", call.pid, env=env, limit=40)
say(heard)
leave(call)
peak = re.search(r"buffers (\d+) peak ([\d.e-]+)", heard)
sound = bool(peak) and int(peak[1]) > 0 and float(peak[2]) > 0.01
say("SOUND OF THE CALL RECORDED", sound)
sys.exit(0 if good and sound and "accessibility true screen true" in access else 7)
