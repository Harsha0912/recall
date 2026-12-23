import datetime, gzip, json, os, pathlib, plistlib, shutil, subprocess, sys, threading, time, urllib.error, urllib.parse, urllib.request

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import table

if os.environ.get("RECALL_CLOUD_JOB") != "1":
    sys.exit("Only for cloud Macs. Nothing was started.")
work = pathlib.Path(sys.argv[1]).resolve()
app, label, modes = pathlib.Path(sys.argv[2]), sys.argv[3], sys.argv[4].split(",")
PORT = 45123
SECRET = "org.example.secret"
PAGES = [
    ("Copper lantern repair", "F2E3B0", "copper lantern repair|The glass needs a new seal before Friday.|Ask the workshop about the hinge."),
    ("Copper lantern invoice", "CFE8D5", "copper lantern invoice|Two panes and one hinge, paid in cash.|Keep the receipt with the manual."),
    ("Violet harbour tickets", "D9D2F0", "violet harbour tickets|The ferry leaves at nine from the north pier.|Bring the blue folder."),
    ("Walnut ladder order", "F3D3C1", "walnut ladder order|Six rungs, sanded, no varnish.|Delivery takes about ten days."),
    ("Silver compass map", "CDE3F2", "silver compass map|The trail turns left after the old mill.|Print one copy for the car."),
    ("Amber kettle recipe", "F7E9A8", "amber kettle recipe|Steep the leaves for four minutes.|Add lemon at the end."),
]
data = work / f"data-{label}"
shots = work / f"shots-{label}"
for folder in (data, shots, work / "models"):
    folder.mkdir(mode=0o700, exist_ok=True)
result = {"label": label, "notes": [], "scenes": []}
began = time.time()


def say(*words):
    print(*words, flush=True)


def note(*words):
    line = f"{time.time() - began:.1f} " + " ".join(map(str, words))
    result["notes"].append(line)
    say("NOTE", line)


def stamp(moment):
    return datetime.datetime.fromtimestamp(moment, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%fZ")[:-4] + "Z"


def when(text):
    return datetime.datetime.fromisoformat(text.replace("Z", "+00:00")).timestamp()


def snap(name, cursor=True):
    path = shots / f"{name}.png"
    if drive:
        drive("shot", path, "yes" if cursor else "no")
    return str(path)


class Talk:
    def __init__(self, *command, env=None):
        self.process = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, bufsize=1, env=env)

    def line(self, text):
        self.process.stdin.write(text + "\n")
        self.process.stdin.flush()
        return self.process.stdout.readline().strip()

    def __call__(self, *words):
        reply = self.line("\t".join(map(str, words)))
        return json.loads(reply)["answer"] if reply else None


def stage(name, bundle, size="22"):
    contents = work / f"{name}.app/Contents"
    if not contents.exists():
        (contents / "MacOS").mkdir(parents=True)
        shutil.copy2(work / "stage", contents / "MacOS/stage")
        (contents / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleExecutable": "stage", "CFBundleIdentifier": bundle, "CFBundleName": name,
            "CFBundlePackageType": "APPL", "CFBundleVersion": "1", "NSHighResolutionCapable": True,
        }))
    talk = Talk(str(contents / "MacOS/stage"), size)
    talk.process.stdout.readline()
    return talk


def settings(excluded):
    file = data / "config.json"
    file.write_text(json.dumps({"excludedBundleIDs": excluded, "server": {"enabled": True, "port": PORT}}))
    file.chmod(0o600)


def control(own, more=True):
    file = data / "control.json"
    staged = data / ".control-test"
    staged.write_text(json.dumps({
        "paused": False, "callMode": False, "visualRecordEnabled": True,
        "visualTrial": {"steadySampling": True, "keepUnreadAddressLocally": False},
        "ownWindows": own, "ownWindowsMore": more,
    }))
    staged.chmod(0o600)
    staged.replace(file)


def mode(text):
    (work / "filter-mode").write_text(text)


def ask(path, body=None, **parameters):
    request = urllib.request.Request(f"http://127.0.0.1:{PORT}{path}?" + urllib.parse.urlencode(parameters), data=body)
    try:
        request.add_header("Authorization", "Bearer " + (data / "server-token").read_text().strip())
        if body:
            request.add_header("Content-Type", "application/json")
        with urllib.request.urlopen(request, timeout=40) as reply:
            return reply.read()
    except urllib.error.HTTPError as error:
        note("server", path, error.code, error.read()[:200])
    except OSError as error:
        note("server", path, error)
    return b""


def tool(name, **arguments):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": name, "arguments": arguments}}).encode()
    return ask("/mcp", body=body).decode(errors="replace")


def status():
    try:
        return json.loads((data / "app-status.json").read_text())
    except (OSError, ValueError):
        return {}


recall = drive = None
environment = {}
known = set()


def cli(*words):
    done = subprocess.run([str(app / "Contents/MacOS/recall"), *words], env=environment, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=60)
    note("recall", *words, "exit", done.returncode, (done.stdout + done.stderr).strip().replace("\n", " / ")[:160])
    return done.returncode == 0


def launch(own, *words):
    global recall, drive, environment
    control(own)
    environment = env = dict(
        os.environ, RECALL_DATA_DIR=str(data), RECALL_MODELS_DIR=str(work / "models"), RECALL_VIDEO_SEGMENT_SECONDS="10",
        RECALL_KEYCHAIN_SERVICE=f"invalid.recall.window.{os.getpid()}", RECALL_TEST_HOOKS="1",
        DYLD_INSERT_LIBRARIES=str(work / "slow.dylib"), OWN_WINDOW_LOOP_FOLDER=str(work),
    )
    recall = subprocess.Popen([str(app / "Contents/MacOS/RecallApp"), *words], env=env, stdin=subprocess.DEVNULL, stdout=open(work / f"app-{label}.log", "a"), stderr=subprocess.STDOUT)
    threading.Thread(target=recall.wait, daemon=True).start()
    time.sleep(8)
    drive = Talk(str(work / "drive"), str(recall.pid))
    known.add(recall.pid)


def panel():
    found = [w for w in drive("panel") or [] if w["frame"]]
    search = [w for w in found if w["title"] == "Recall Search"]
    return (search or found or [{"frame": None}])[0]["frame"]


def close():
    for _ in range(4):
        if not panel():
            return
        drive("key", 13, "c")
        time.sleep(0.4)
    note("the panel did not close")


def open_search():
    drive("key", 3, "o")
    for _ in range(40):
        if panel():
            return
        time.sleep(0.05)
    note("Quick Search did not open")


def is_marking():
    return any("Marking" in word for word in drive("menubar") or [])


def mark(on):
    if marking == "always" or is_marking() == on:
        return
    for _ in range(3):
        drive("fn")
        time.sleep(0.5)
        if is_marking() == on:
            return
    note("marking did not turn", "on" if on else "off")


def enable_marker():
    open_search()
    time.sleep(1)
    drive("key", 43, "c")
    time.sleep(1.5)
    place = drive("find", "Shortcuts")
    if place:
        drive("click", place[0] + place[2] / 2, place[1] + place[3] / 2)
        time.sleep(1.2)
    pressed = drive("switch", "Enable time marker for this launch")
    if pressed:
        drive("click", pressed[0] + pressed[2] / 2, pressed[1] + pressed[3] / 2)
    time.sleep(1)
    single = drive("find", "Single Tap")
    if single:
        drive("click", single[0] + single[2] / 2, single[1] + single[3] / 2)
    time.sleep(0.6)
    note("marker says", [w for w in drive("words") or [] if "mark" in w.lower() or "Fn" in w][-6:])
    snap("marker-settings")
    if not pressed:
        note("no marker switch, words:", (drive("words") or [])[:60])
    close()
    time.sleep(0.8)
    drive("fn")
    time.sleep(0.6)
    works = is_marking()
    note("marker pressed", pressed, "Fn starts marking", works, "menu bar", drive("menubar"))
    if works:
        drive("fn")
        time.sleep(0.6)
    return works


def cost():
    spent = subprocess.run(["/bin/ps", "-o", "time=", "-p", str(recall.pid)], capture_output=True, text=True).stdout.strip()
    seconds = 0.0
    for part in spent.replace("-", ":").split(":"):
        seconds = seconds * 60 + float(part or 0)
    files = [p.stat() for p in data.rglob("*.mp4*") if p.is_file()]
    return {"at": time.time(), "cpu": seconds, "files": len(files), "bytes": sum(f.st_size for f in files)}


def scene(name, how, script):
    mode(how)
    time.sleep(6)
    notes.line("page|Chat about the plan|FFFFFF|Chat about the plan|Morning: the draft looks fine.|Afternoon: call the printer.")
    time.sleep(2)
    this = {"name": name, "label": f"{label} {name}", "mode": how, "marking": marking, "steps": [], "began": time.time()}
    result["scenes"].append(this)
    prefix = f"{len(result['scenes'])}-"
    here = {"area": None, "count": 0}

    def step(what, action, dwell, kind="recall", both=True, **more):
        start = time.time()
        action()
        acted = time.time()
        time.sleep(dwell * 0.5)
        area = panel()
        pointer = None
        if area:
            here["area"] = area
            here["count"] += 1
            pointer = [area[0] + 330 + 23 * (here["count"] % 9), area[1] + 170 + 19 * (here["count"] % 11)]
            drive("move", *pointer)
        time.sleep(dwell * 0.5)
        shown = f"{len(this['steps'])} {what}"
        own = [[w["layer"], w["frame"]] for w in drive("screen") or [] if w["pid"] == recall.pid]
        shot_at = time.time()
        picture = snap(prefix + shown.replace(" ", "-"))
        bare = snap(prefix + shown.replace(" ", "-") + "-bare", False) if both and pointer else None
        now = status()
        said = next((line for line in now.get("sources") or [] if line.startswith("Recall windows")), "")
        this["steps"].append(dict(more, said=said, saidAt=now.get("writtenAt"), name=shown, kind=kind, began=start, acted=acted, ended=time.time(), panel=area, pointer=pointer, own=own, shotAt=shot_at, cursorPicture=picture, plainPicture=bare))

    step("behind", lambda: None, 1, kind="behind")
    mark(True)
    this["marked"] = time.time()
    this["cost"] = [cost()]
    time.sleep(1)
    area = [280, 97, 720, 490]
    this["over"] = [w for w in drive("screen") or [] if w["pid"] not in known and w["frame"][0] < area[0] + area[2] and w["frame"][0] + w["frame"][2] > area[0] and w["frame"][1] < area[1] + area[3] and w["frame"][1] + w["frame"][3] > area[1] and 0 <= w["layer"] < 2000 and w["owner"] not in ("Window Server", "Dock")]
    if this["over"]:
        note("something else is on top", this["over"])
    script(step)
    mark(False)
    this["unmarked"] = time.time()
    this["area"] = here["area"]
    this["status"] = (status().get("sources") or [])[:30]
    time.sleep(14)
    this["ended"] = time.time()
    this["cost"].append(cost())
    asking = [w["frame"] for w in drive("screen") or [] if w["owner"] == "UserNotificationCenter"]
    say("QUESTION FROM MACOS ON SCREEN", name, asking or "none")
    changes = [json.loads(x) for x in (work / "filter-log.jsonl").read_text().splitlines()] if (work / "filter-log.jsonl").exists() else []
    for s in this["steps"]:
        if s["kind"] != "behind":
            say("OWN", s["name"], "windows", s["own"], "filter changes at", [round(x["asked"] - s["began"], 1) for x in changes if s["began"] <= x.get("asked", 0) < s["ended"]])
    say("SCENE", name, how, "steps", len(this["steps"]), "seconds", round(this["ended"] - this["began"]))


def half(step):
    normal(step, 1)


def normal(step, rounds=2):
    for first, rest in [("copper", " lantern"), ("walnut", " ladder")][:rounds]:
        step("open", open_search, 1.6, kind="empty", title="Quick Search", repeats=True)
        step("type " + first, lambda: drive("type", 0.17, first), 1.2, kind=first, query=first)
        step("type" + rest, lambda: drive("type", 0.17, rest), 2.2, kind=first, query=first + rest)
        step("result " + first, lambda: drive("key", 36), 3.2, kind="detail " + first, title="Opened memory")
        step("back " + first, lambda: drive("key", 53), 1.6, kind=first, query=first + rest, repeats=True)
        step("closed", close, 2.5, kind="behind")


def fast(step):
    step("open", open_search, 0.6, kind="empty", title="Quick Search", both=False, repeats=True)
    step("type violet harbour", lambda: drive("type", 0.07, "violet harbour"), 0.5, kind="violet", query="violet harbour", both=False)
    step("delete all", lambda: [drive("key", 51) for _ in range(14)], 0.4, kind="empty", title="Quick Search", both=False, repeats=True)
    step("type silver compass", lambda: drive("type", 0.07, "silver compass"), 0.8, kind="silver", query="silver compass", both=False)
    step("closed", close, 0.6, kind="behind", both=False)
    step("open again", open_search, 0.7, kind="empty", title="Quick Search", both=False, repeats=True)
    step("closed again", close, 0.5, kind="behind", both=False)
    step("open third", open_search, 0.7, kind="empty", title="Quick Search", both=False, repeats=True)
    step("type amber", lambda: drive("type", 0.07, "amber"), 0.7, kind="amber", query="amber", both=False)
    step("closed last", close, 0.5, kind="behind", both=False)


def still(step):
    step("open", open_search, 1.2, kind="empty", title="Quick Search")
    step("type and wait", lambda: drive("type", 0.15, "silver compass"), 16, kind="silver", query="silver compass")
    step("closed", close, 2, kind="behind")


def breaks(step):
    this = result["scenes"][-1]
    this["breaks"] = []

    def search(word):
        if not panel():
            open_search()
            time.sleep(0.5)
        drive("key", 0, "c")
        drive("type", 0.12, word)

    def inside(name, word, begin, end):
        this["breaks"].append({"name": name, "word": word, "worked": begin(), "from": time.time()})
        time.sleep(1)
        step(f"during {name}", lambda: search(word), 4, kind="during " + name, both=False)
        close()
        this["breaks"][-1]["to"] = time.time()
        this["breaks"][-1]["ended"] = end()
        time.sleep(6)
        mark(True)
        time.sleep(1)

    step("before pause", lambda: search("copper"), 3, kind="copper", query="copper")
    inside("pause", "amber", lambda: cli("pause"), lambda: cli("resume"))
    step("after pause", lambda: search("walnut"), 3, kind="walnut", query="walnut")
    inside("lock", "violet", lambda: cli("debug", "simulate", "lock"), lambda: cli("debug", "simulate", "unlock"))
    step("after lock", lambda: search("silver"), 3, kind="silver", query="silver")
    time.sleep(1)
    stopped = time.time()
    cli("quit")
    for _ in range(40):
        if recall.poll() is not None:
            break
        time.sleep(0.5)
    note("quit by itself", recall.poll() is not None, "seconds", round(time.time() - stopped, 1))
    if recall.poll() is None:
        recall.kill()
        time.sleep(2)
    drive.process.kill()
    launch("whileMarking")
    time.sleep(5)
    note("after restart: marker works", enable_marker())
    mark(True)
    time.sleep(1)
    step("after restart", lambda: search("juniper"), 3, kind="juniper", query="juniper")
    step("closed", close, 1, kind="behind")


def resumes(step):
    def is_paused():
        return json.loads((data / "control.json").read_text()).get("paused")

    def write(word):
        if not panel():
            open_search()
            time.sleep(0.4)
        drive("key", 0, "c")
        drive("type", 0.12, word)

    def shortcut():
        drive("key", 15, "toc")

    ways = [
        ("app", shortcut, shortcut, 3),
        ("command line", lambda: cli("pause"), lambda: cli("resume"), 3),
        ("app quick", shortcut, shortcut, 0.3),
        ("command line quick", lambda: cli("pause"), lambda: cli("resume"), 0),
    ]
    for name, stop, go, wait in ways:
        step(f"{name} before", lambda: write("copper"), 3, kind="copper", query="copper")
        began_at = time.time()
        stop()
        paused_at = time.time()
        time.sleep(wait)
        was = is_paused()
        go()
        gone = time.time()
        time.sleep(0.5)
        note(f"RESUME {name}: paused {was} then {is_paused()}, pause to resume {gone - began_at:.2f} s, resume alone {gone - paused_at - wait:.2f} s")
        step(f"{name} same window", lambda: None, 4, kind="copper", query="copper", repeats=True)
        step(f"{name} changed", lambda: write("walnut"), 4, kind="walnut", query="walnut")
        close()
        time.sleep(0.6)
        step(f"{name} new window", lambda: write("amber"), 4, kind="amber", query="amber")
        close()
        time.sleep(1)
    if is_paused():
        cli("resume")


def shape(path):
    raw = pathlib.Path(path).read_bytes()
    at = 2
    while at + 9 < len(raw):
        kind, size = raw[at + 1], int.from_bytes(raw[at + 2:at + 4], "big")
        if kind in (0xC0, 0xC1, 0xC2):
            return int.from_bytes(raw[at + 7:at + 9], "big") / max(1, int.from_bytes(raw[at + 5:at + 7], "big"))
        at += 2 + size
    return 0


def line_of(now):
    return next((x.strip() for x in now.get("sources") or [] if x.startswith("Recall windows")), "")


def again(starts=6):
    global marking
    marking = "always"
    record = {"name": "again", "tries": [], "began": time.time()}
    result["again"] = record
    changing = threading.Event()
    done = threading.Event()

    def change():
        count = 0
        while not done.is_set():
            if changing.is_set():
                count += 1
                notes.line(f"quiet|Counting along|number {count} of the made-up list|line {count * 7 % 97} and {count * 13 % 89}")
            time.sleep(0.2)

    def write(word):
        if not panel():
            open_search()
            time.sleep(0.4)
        drive("key", 0, "c")
        drive("type", 0.08, word)

    def shortcut():
        drive("key", 15, "toc")

    ways = {"command line": (lambda: cli("pause"), lambda: cli("resume")), "app": (shortcut, shortcut)}
    threading.Thread(target=change, daemon=True).start()
    words = ["copper", "walnut", "amber", "violet"]
    for start in range(starts):
        drive.process.kill()
        if recall.poll() is None:
            cli("quit")
            for _ in range(40):
                if recall.poll() is not None:
                    break
                time.sleep(0.25)
        if recall.poll() is None:
            recall.kill()
            time.sleep(2)
        launch("always")
        notes.line("place|10|90|265|640")
        gaps = [0, 0.2, 0.4, 0.55, 0.7, 1.2] if start % 2 else [0.1, 0.3, 0.5, 0.65, 0, 1.5]
        for number, wait in enumerate(gaps + [2.5]):
            way = "app" if number < len(gaps) else "command line"
            stop, go = ways[way]
            first, second, third = (words[(number + k) % 4] for k in range(3))
            close()
            write(first)
            changing.set()
            time.sleep(3)
            row = {"start": start, "try": number, "way": way, "gap": wait, "words": [first, second, third], "before": line_of(status())}
            row["pause"] = time.time()
            stop()
            row["paused"] = time.time()
            time.sleep(wait)
            if wait >= 1:
                row["wasPaused"] = json.loads((data / "control.json").read_text()).get("paused")
            row["resume"] = time.time()
            go()
            row["resumed"] = time.time()
            time.sleep(1.5)
            if json.loads((data / "control.json").read_text()).get("paused"):
                row["again"] = True
                shortcut()
                row["resumed"] = time.time()
            time.sleep(5)
            now = status()
            row["said"], row["saidAt"] = line_of(now), now.get("writtenAt")
            row["isPaused"] = json.loads((data / "control.json").read_text()).get("paused")
            row["same"] = time.time()
            write(second)
            time.sleep(2.5)
            row["changed"] = time.time()
            close()
            time.sleep(0.4)
            write(third)
            time.sleep(2.5)
            row["fresh"] = time.time()
            changing.clear()
            if row["said"].endswith("paused"):
                control("off")
                time.sleep(1.5)
                control("always")
                time.sleep(2)
            record["tries"].append(row)
            say("TRY", label, json.dumps({k: row.get(k) for k in ("start", "try", "way", "gap", "before", "wasPaused", "again", "isPaused", "said")}))
    done.set()
    close()
    time.sleep(14)
    record["ended"] = time.time()
    judge_again(record)


def judge_again(record):
    frames, texts, entries = [], [], []
    folder = work / f"frames-{label}-again"
    folder.mkdir(exist_ok=True)
    for row in record["tries"]:
        for frame in json.loads(ask("/v1/frames", since=stamp(row["pause"] - 3), until=stamp(row["fresh"] + 2), limit=1000) or b"{}").get("frames", []):
            picture = ask("/v1/frame", id=frame["id"])
            if picture:
                path = folder / f"{frame['id']}.jpg"
                path.write_bytes(picture)
                frames.append((when(frame["capturedAt"]), abs(shape(path) - 720 / 490) < 0.05))
        end = stamp(row["fresh"] + 2)
        for _ in range(8):
            page = json.loads(ask("/v1/timeline", since=stamp(row["pause"] - 3), until=end, limit=200) or b"{}")
            for item in page.get("entries") or []:
                begin = when(item["startedAt"])
                entries.append((item.get("app"), begin, when(item.get("endedAt") or item["startedAt"]), item.get("text") or ""))
            if not page.get("hasMore") or page.get("nextUntil") in (None, end):
                break
            end = page["nextUntil"]
    frames, entries = sorted(set(frames)), sorted(set(entries), key=lambda e: e[1])
    record["pictures"], record["entries"] = frames, entries
    total = {}
    for row in record["tries"]:
        inside = (row["paused"] + 1, row["resume"] - 1)
        saved = [f for f in frames if inside[0] <= f[0] <= inside[1]] + [e for e in entries if inside[0] <= e[1] <= inside[1]]
        parts = {}
        for name, begin, end, word in (("same", row["resumed"], row["same"], row["words"][0]), ("changed", row["same"], row["changed"], row["words"][1]), ("new", row["changed"], row["fresh"], row["words"][2])):
            text = any(e[0] == "Recall" and e[2] >= begin and e[1] <= end and f"Search: {word}" in e[3] for e in entries)
            parts[name] = [text, sum(own for at, own in frames if begin <= at + 0.5 and at <= end)]
        ordinary = any(e[0] == "Garden Notes" and e[2] >= row["resumed"] + 1 and e[1] <= row["fresh"] for e in entries)
        row.update(parts=parts, ordinary=ordinary, insidePause=len(saved))
        off = not parts["changed"][0] and not parts["new"][0] and not parts["changed"][1] and not parts["new"][1]
        row["off"] = off
        kept = total.setdefault(row["way"], [0, 0, 0, 0])
        kept[0] += 1
        kept[1] += off
        kept[2] += row["said"].endswith("paused")
        kept[3] += len(saved)
        say("AGAIN", label, row["start"], row["try"], row["way"], row["gap"], "text and pictures", json.dumps(parts), "ordinary text again", ordinary, "saved inside the pause", len(saved), "status", repr(row["said"]))
    for way, (count, off, said, inside) in total.items():
        say(f"RESUMED {label} {way}: tries {count} stayed off {off} status said paused {said} things saved inside a pause {inside}")
    say(f"PART DONE again {label}")


def dark(step):
    step("open", open_search, 2, kind="empty", title="Quick Search")
    step("type copper", lambda: drive("type", 0.17, "copper"), 3, kind="copper", query="copper")
    step("result copper", lambda: drive("key", 36), 4, kind="detail copper", title="Opened memory")
    step("closed", close, 2, kind="behind")


def go_dark():
    recall.kill()
    time.sleep(3)
    drive.process.kill()
    subprocess.run(["/usr/bin/defaults", "write", "-g", "AppleInterfaceStyle", "Dark"])
    launch("whileMarking")
    time.sleep(5)
    note("dark: marker works", enable_marker())
    scene("dark", "0 late", dark)
    subprocess.run(["/usr/bin/defaults", "delete", "-g", "AppleInterfaceStyle"])


def keep_pairs(this, number):
    folder = work / f"pairs-{label}"
    folder.mkdir(exist_ok=True)
    kept = 0
    for step in this["steps"]:
        best = [s for s in this["shots"] if s["windowOnly"] and table.during(step, s) and table.shows(step, s, this["steps"])]
        if not best or kept == 3 or step["kind"] == "behind" or (this["name"] == "rest" and not step["name"].split()[1] == "rest"):
            continue
        shot = max(best, key=lambda s: s["at"])
        kept += 1
        name = f"{number}-{this['name']}-{step['name'].replace(' ', '-')}"
        shutil.copy2(work / f"frames-{label}-{number}" / f"{shot['id']}.jpg", folder / f"{name}-recall.jpg")
        shutil.copy2(step["cursorPicture"], folder / f"{name}-screen.png")
        with open(folder / "times.txt", "a") as times:
            times.write(f"{name}: Recall saved {stamp(shot['at'])}, my screen picture {stamp(step['shotAt'])}\n")


def covered(this):
    found = []
    for shot in this["shots"]:
        step = next((s for s in this["steps"] if table.during(s, shot) and table.shows(s, shot, this["steps"])), None)
        text = table.words(shot)
        if shot["windowOnly"] and step and "detail" in step["kind"] and any(w in text for w in ("top matches", "latest moments", "search what you")):
            found.append(shot["id"])
    return found


def dwell(step):
    step("open", open_search, 3, kind="empty", title="Quick Search")
    for word, seconds in (("copper", 0.7), ("walnut", 1.0), ("silver", 1.3), ("amber", 1.6), ("violet", 2.0), ("juniper", 3.0)):
        def write():
            drive("key", 0, "c")
            drive("type", 0.12, word)
        step(f"hold {word} {seconds}", write, seconds, kind=word, query=word, both=False)
    step("closed", close, 1, kind="behind", both=False)


def refused(step):
    step("open", open_search, 1.2, kind="empty", title="Quick Search", repeats=True)
    step("type juniper", lambda: drive("type", 0.15, "juniper shelf"), 5, kind="juniper", query="juniper shelf")
    step("refused memory", lambda: drive("key", 36), 7, kind="refused", title="Opened memory")
    step("closed", close, 2, kind="behind")


def remembered(step):
    for word, query in (("hazel", "hazel frame"), ("cedar", "cedar bench"), ("juniper", "juniper shelf")):
        step("open", open_search, 1.2, kind="empty", title="Quick Search", repeats=True)
        step("type " + word, lambda: drive("type", 0.12, query), 3, kind=word, query=query)
        step(word + " memory", lambda: drive("key", 36), 8, kind=word + " memory", title="Opened memory")
        step("closed", close, 2, kind="behind")


def recent(step):
    for _ in range(2):
        step("open", open_search, 1.2, kind="empty", title="Quick Search", repeats=True)
        step("type poplar", lambda: drive("type", 0.12, "poplar tray"), 3, kind="poplar", query="poplar tray", repeats=True)
        step("poplar memory", lambda: drive("key", 36), 8, kind="poplar memory", title="Opened memory")
        step("closed", close, 2, kind="behind")


def fetch(this, number):
    since, until = this["marked"] - 3, this["unmarked"] + 4
    listed = json.loads(ask("/v1/frames", since=stamp(since), until=stamp(until), limit=1000) or b"{}").get("frames", [])
    folder = work / f"frames-{label}-{number}"
    folder.mkdir(exist_ok=True)
    found = []
    for frame in listed:
        picture = ask("/v1/frame", id=frame["id"])
        if picture:
            path = folder / f"{frame['id']}.jpg"
            path.write_bytes(picture)
            found.append((frame, str(path)))
    return found


def opened(step):
    for number in range(8):
        word, query = (("copper", "copper lantern invoice"), ("violet", "violet harbour"), ("walnut", "walnut ladder"), ("amber", "amber kettle"))[number % 4]
        step("open", open_search, 1.2, kind="empty", title="Quick Search", both=False, repeats=True)
        step(f"type {word} {number}", lambda: drive("type", 0.12, query), 3, kind=word, query=query, both=False, repeats=True)
        step(f"{word} memory {number}", lambda: drive("key", 36), 6, kind="detail " + word, title="Opened memory", both=False)
        step("closed", close, 1.5, kind="behind", both=False)


def timeline(step):
    step("open", open_search, 1.2, kind="empty", title="Quick Search")
    step("type walnut", lambda: drive("type", 0.12, "walnut ladder"), 2.5, kind="walnut", query="walnut ladder")
    step("result walnut", lambda: drive("key", 36), 4, kind="detail walnut", title="Opened memory")
    step("timeline", lambda: drive("key", 15, "c"), 5, kind="timeline", title="Timeline")
    step("timeline earlier", lambda: [drive("key", 126) for _ in range(2)], 4, kind="timeline earlier", title="Timeline")
    step("timeline scrub", lambda: [drive("key", 124) for _ in range(3)], 3, kind="timeline scrub", title="Timeline")

    def pull():
        area = panel()
        if area:
            drive("drag", area[0] + area[2] * 0.7, area[1] + area[3] * 0.82, area[0] + area[2] * 0.35, area[1] + area[3] * 0.82)
    step("timeline dragged", pull, 5, kind="timeline dragged", title="Timeline")
    step("closed", close, 2, kind="behind")


def pages(step):
    step("open", open_search, 1.2, kind="empty", title="Quick Search")
    step("settings", lambda: drive("key", 43, "c"), 2.5, kind="settings first", title="Settings")
    for name in ("Recording", "Calls & Sound", "AI Apps on This Mac", "Cloud AI Apps", "Hidden from AI", "Shortcuts", "Storage", "Startup & Updates", "Permissions", "Status", "Developer"):
        def choose():
            place = drive("find", name)
            if place:
                drive("click", place[0] + place[2] / 2, place[1] + place[3] / 2)
            else:
                note("no settings page", name)
        step("settings " + name.lower().replace("&", "and"), choose, 2.5, kind="settings " + name, title="Settings: " + name)
    step("closed", close, 2, kind="behind")


def moved(step):
    step("open", open_search, 1.5, kind="empty", title="Quick Search")
    step("type copper", lambda: drive("type", 0.12, "copper lantern"), 2.5, kind="copper", query="copper lantern")

    def pull():
        area = panel()
        if area:
            drive("drag", area[0] + area[2] / 2, area[1] + 6, area[0] + area[2] / 2 + 120, area[1] + 66)
    step("moved", pull, 3, kind="copper", query="copper lantern", repeats=True)
    step("pinned", lambda: note("pin pressed", drive("press", "Pin Quick Search")), 3, kind="copper", query="copper lantern", repeats=True)
    step("another app in front", lambda: drive("click", 200, 600), 3, kind="copper", query="copper lantern", repeats=True)
    note("in front after the click", drive("front"), "Recall is", recall.pid, "panel", panel())
    step("back in the window", open_search, 3, kind="copper", query="copper lantern", repeats=True)
    note("unpin pressed", drive("press", "Unpin Quick Search"))
    step("closed", close, 2, kind="behind")


def rest(step):
    step("open", open_search, 1.2, kind="empty", title="Quick Search")
    step("type copper", lambda: drive("type", 0.12, "copper"), 3, kind="copper", query="copper")
    for number in range(5):
        step(f"rest {number}", lambda: None, 6, kind="copper", query="copper", repeats=True)
    step("result copper", lambda: drive("key", 36), 6, kind="detail copper", title="Opened memory")
    for number in range(5, 8):
        step(f"rest {number}", lambda: None, 6, kind="detail copper", title="Opened memory", repeats=True)
    step("closed", close, 2, kind="behind")


def wander(step):
    this = result["scenes"][-1]
    step("open", open_search, 1.2, kind="empty", title="Quick Search")
    step("type copper", lambda: drive("type", 0.12, "copper"), 5, kind="copper", query="copper")

    def move():
        area = panel()
        this["wandered"] = drive("wander", 20, area[0] + 360, area[1] + 375) if area else None
    step("moving", move, 0.1, kind="copper", query="copper", repeats=True)
    step("closed", close, 2, kind="behind")


def lists_tool(*words):
    done = subprocess.run([str(work / f"count-{label}/ListCount"), str(data), SECRET, *map(str, words)], capture_output=True, text=True, timeout=120)
    for line in (done.stdout + done.stderr[-300:]).splitlines():
        if not line.startswith("LISTFRAME"):
            say(line)
    return done.returncode == 0


def three_settings(given):
    order = [("list-b", [SECRET], False), ("list-a", [], False), ("list-c", [SECRET], True)] if given else [("list-a", [], False), ("list-b", [SECRET], False), ("list-c", [SECRET], True)]
    for name, excluded, more in order:
        settings(excluded)
        control(marking, more)
        time.sleep(10)
        note(name, "settings", (data / "config.json").read_text()[:90], "more", json.loads((data / "control.json").read_text()).get("ownWindowsMore"))
        scene(name, "0 late", remembered)
        this = result["scenes"][-1]
        this["fetched"] = fetch(this, len(result["scenes"]) - 1)


def moments(since, until):
    kept, sample, end = [], [], stamp(until)
    for _ in range(40):
        page = json.loads(ask("/v1/timeline", since=stamp(since), until=end, limit=200) or b"{}")
        rows = page.get("entries") or []
        sample = sample or rows[:3]
        for row in rows:
            if row.get("app") == "Recall":
                found = {"began": when(row["startedAt"]), "ended": when(row.get("endedAt") or row["startedAt"]), "title": row.get("windowTitle") or "", "text": row.get("text") or ""}
                if found not in kept:
                    kept.append(found)
        if not page.get("hasMore") or page.get("nextUntil") in (None, end):
            break
        end = page["nextUntil"]
    return kept, sample


def nearby(this, more):
    lines, out, ruled = [], 0, 0
    recall_texts, _ = moments(began, this["unmarked"] + 4)
    for s in this["steps"]:
        if s.get("title") != "Opened memory":
            continue
        word = s["kind"].replace("detail ", "").split()[0]
        if any(m["title"] == "Opened memory" and s["began"] - 1 <= m["began"] <= s["ended"] for m in this["moments"]):
            continue
        out += 1
        pages = [when(row[2]) for row in result.get("seeded", []) if row[0] == "Garden Notes" and word in (row[1] or "").lower()]
        close_by = [m for m in recall_texts if pages and m["began"] < s["acted"] and abs(m["began"] - max(pages)) <= 120]
        ruled += bool(close_by)
        lines.append(f"LEFTOUT {this['name']} {s['name']}: page time known {bool(pages)} Recall texts within 2 minutes {len(close_by)} status {s['said']!r} at {s['saidAt']}")
    lines.append(f"LEFTOUT {this['name']} record more {more}: {out} opened memories without text, {ruled} of them near a Recall text")
    return lines


def saved_titles():
    rows = json.loads(ask("/v1/timeline", since=stamp(began), until=stamp(time.time()), limit=200) or b"{}").get("entries") or []
    return {row.get("windowTitle") for row in rows if row.get("app") == "Garden Notes"}


def finish_part(this):
    number = result["scenes"].index(this)
    if this.get("collected"):
        return
    this["collected"] = True
    try:
        for line in collect(this, number):
            say(line)
        say(f"PART DONE {number} {this['label']} {this['mode']}")
    except Exception as error:
        note("collect", this["label"], this["mode"], repr(error)[:300])
        say(f"PART FAILED {number} {this['label']} {this['mode']}")
    (work / f"result-{label}.json.gz").write_bytes(gzip.compress(json.dumps(result).encode()))


def collect(this, number):
    since, until = this["marked"] - 3, this["unmarked"] + 4
    found = this.pop("fetched", None) or fetch(this, number)
    listed = [frame for frame, _ in found]
    names = [s["name"] for s in this["steps"]]
    wanted = [{"id": str(frame["id"]), "path": path, "truths": names} for frame, path in found]
    truths = [{k: s[k] for k in ("name", "cursorPicture", "plainPicture", "panel", "pointer")} for s in this["steps"]]
    area = this["area"] or [0, 0, screen[2], screen[3]]
    plan = work / f"plan-{number}.json"
    plan.write_text(json.dumps({"width": int(screen[2]), "height": int(screen[3]), "area": area, "truths": truths, "shots": wanted}))
    done = subprocess.run([str(work / "check"), str(plan)], capture_output=True, text=True, timeout=600)
    read = json.loads(done.stdout or "{}")
    if not read:
        note("the checker failed", done.stderr[-300:])
    at = {str(f["id"]): when(f["capturedAt"]) for f in listed}
    this["shots"] = [dict(row, id=i, at=at[i]) for i, row in sorted((read.get("shots") or {}).items(), key=lambda p: at[p[0]])]
    this["truths"], this["fields"] = read.get("truths"), read.get("fields")
    this["moments"], this["sampleRows"] = moments(since, until)
    this["agent"] = {
        "timeline": tool("get_timeline", since=stamp(this["marked"]), until=stamp(this["unmarked"]))[:6000],
        "search": tool("search", q="copper", since=stamp(this["marked"]), until=stamp(this["unmarked"]), app="Recall")[:3000],
    }
    if this["name"] == "opened":
        for s in this["steps"]:
            if " memory " in s["name"]:
                word = s["kind"].split()[1]
                near = [x for x in this["shots"] if table.during(s, x) and x["windowOnly"]]
                text = [m for m in this["moments"] if m["title"] == "Opened memory" and s["began"] - 1 <= m["began"] <= s["ended"]]
                truth = " ".join((this["truths"] or {}).get(s["name"]) or [])
                say(f"OPENED {this['mode']} {s['name']}: right page {word in table.plain(truth)} from Recall itself {'Recall •' in truth} drawn pictures {len(near)} text saved {len(text)} status {s['said']!r} at {s['saidAt']}")
    for line in nearby(this, this["name"] not in ("list-a", "list-b", "list-recent")):
        say(line)
    rows = table.judge(this, this["shots"], this["moments"])
    this["rows"] = rows
    printed = table.lines(this, rows)
    if this["name"] == "dark":
        printed.append(f"DARK average brightness of Recall's window pictures {[s.get('average') for s in this['shots'] if s['windowOnly']]}")
    if this["name"] == "rest":
        keep_pairs(this, number)
    own = [s for s in this["shots"] if s["windowOnly"]]
    first, last = this["cost"]
    places = [r for r in rows if r["cursor"] != "-" and not r["cursor"].startswith("0/")]
    printed.append(f"POINTER {label} {this['name']} {this['mode']}: new place in a picture in {len(places)} of {len(rows)} steps")
    printed.append(f"COST {label} {this['name']} {this['mode']}: seconds {last['at'] - first['at']:.1f} app processor seconds {last['cpu'] - first['cpu']:.2f} new video files {last['files'] - first['files']} bytes {last['bytes'] - first['bytes']} pictures {len(this['shots'])} of Recall's window {len(own)}")
    if this.get("wandered"):
        begin, end = this["wandered"]
        printed.append(f"WANDER {label}: {end - begin:.1f} s of moving, pictures of Recall's window in it {sum(begin + 1 <= s['at'] < end - 1 for s in own)}, after it {sum(s['at'] >= end - 1 for s in own)}")
    for gap in this.get("breaks", []):
        during = [s for s in this["shots"] if s["windowOnly"] and gap["from"] <= s["at"] < gap["to"]]
        worded = [s for s in this["shots"] if gap["word"] in table.plain(" ".join(s.get("field") or []))]
        texts = [m for m in this["moments"] if "Search: " + gap["word"] in m["text"] or gap["from"] <= m["began"] < gap["to"]]
        display = [s for s in this["shots"] if not s["windowOnly"] and gap["from"] <= s["at"] < gap["to"]]
        printed.append(f"BREAK {gap['name']} started {gap['worked']} ended {gap['ended']} drawn pictures inside {len(during)} with its word {len(worded)} texts {len(texts)} screen pictures {len(display)}")
    if this["name"] in ("normal", "half", "dark"):
        if "rest" not in sys.argv[4]:
            keep_pairs(this, number)
        printed.append(f"COVERED {this['name']} {this['mode']} pictures with words of a covered page: {len(covered(this))}")
    if this["name"] == "refused" or this["name"].startswith("list-"):
        seen = [s["id"] for s in this["shots"] if "kestrel" in table.words(s)]
        saved = [m["title"] for m in this["moments"] if "kestrel" in m["text"].lower()]
        for s in this["steps"]:
            if s["name"].endswith("memory"):
                word = s["kind"].split()[0]
                truth = table.plain(" ".join((read.get("truths") or {}).get(s["name"]) or []))
                near = [x for x in this["shots"] if table.during(s, x) and (x["windowOnly"] or table.nearest(x, this["steps"]) != "behind")]
                text = [m for m in this["moments"] if m["title"] == "Opened memory" and word in m["text"].lower()]
                printed.append(f"MEMORY {this['name']} {word}: right page {word in truth} other app visible {'kestrel' in truth} pictures {len(near)} with other app {sum('kestrel' in table.words(x) for x in near)} text saved {len(text)}")
        shown = any("kestrel" in table.plain(" ".join(v)) for v in (read.get("truths") or {}).values())
        printed.append(f"REFUSED {this['name']} {this['mode']} scene shows it {shown} pictures with it {len(seen)} texts with it {len(saved)}")
    return printed


notes = secret = None
marking = "whileMarking"
try:
    settings([])
    build = subprocess.run(["/usr/sbin/sysctl", "-n", "kern.osversion"], capture_output=True, text=True).stdout.strip()
    (data / "lock-check.json").write_text(json.dumps({"build": build, "learnedAt": stamp(began)[:19] + "Z"}))
    mode("0 late")
    launch("whileMarking")
    screen = drive("access")["display"]
    note("access", drive("access"))
    for title in ("Start recording", "Done"):
        note("pressed", title, drive("press", title))
        time.sleep(3)
    snap("after-setup")
    note("control", (data / "control.json").read_text()[:400])
    subprocess.run(["/usr/bin/defaults", "write", "com.apple.HIToolbox", "AppleFnUsageType", "-int", "0"])
    notes, secret = stage("Garden Notes", "org.example.notes"), stage("Quiet Notes", SECRET, "110")
    known.update({recall.pid, notes.process.pid, secret.process.pid})
    missing = PAGES
    for _ in range(3):
        for title, color, text in missing:
            notes.line(f"page|{title}|{color}|{text}")
            time.sleep(8)
        notes.line("page|Between pages|FFFFFF|between pages")
        time.sleep(6)
        there = saved_titles()
        missing = [page for page in PAGES if page[0] not in there]
        if not missing:
            break
        note("shown again, not in the history yet", [page[0] for page in missing])
    if missing:
        raise RuntimeError("EXPECTED PAGE MISSING " + ", ".join(page[0] for page in missing))
    secret_from = time.time()
    secret.line("page|Quiet page|E0E0E0|KESTREL|KESTREL|KESTREL")
    secret.line("place|20|90|620|640")
    notes.line("page|Juniper shelf plan|DDEEDD|juniper shelf plan|Three boards and six brackets.|Measure the wall first.")
    notes.line("place|660|90|600|640")
    time.sleep(25)
    snap("secret-page")
    note("windows without a bundle ID", sorted({w["owner"] for w in drive("screen") or [] if w.get("bundle") == "none"}))
    if modes in (["lists"], ["given"]):
        for title in ("Birch stool", "Cedar bench", "Maple desk"):
            notes.line(f"page|{title} plan|DDEEDD|{title.lower()} plan|Four legs and one long rail.|Sand it twice.")
            time.sleep(10)
        secret.process.stdin.close()
        secret_to = time.time()
        time.sleep(130 if modes == ["given"] else 8)
        for title in ("Linden clock", "Hazel frame", "Willow tray"):
            notes.line(f"page|{title} plan|DDEEDD|{title.lower()} plan|Two corners and a glass front.|Hang it by the door.")
            time.sleep(10)
    notes.line("place|90|90|1100|690")
    if modes not in (["lists"], ["given"]):
        secret.process.stdin.close()
    notes.line("page|Chat about the plan|FFFFFF|Chat about the plan|Morning: the draft looks fine.")
    time.sleep(14)
    if modes not in (["lists"], ["given"]):
        settings([SECRET])
    note("seeded", len(json.loads(ask("/v1/frames", since=stamp(began), until=stamp(time.time()), limit=1000) or b"{}").get("frames", [])), "pictures;", (status().get("sources") or [])[:8])
    rows = json.loads(ask("/v1/timeline", since=stamp(began), until=stamp(time.time()), limit=200) or b"{}").get("entries") or []
    result["seeded"] = [[row.get("app"), row.get("windowTitle"), row.get("startedAt"), row.get("endedAt")] for row in rows]
    say("SEEDED", len(rows), "entries; of the excluded app", [row for row in result["seeded"] if row[0] == "Quiet Notes"])
    wanted = ["Juniper shelf plan"] + (["Cedar bench plan", "Hazel frame plan"] if modes in (["lists"], ["given"]) else [])
    absent = [title for title in wanted if title not in saved_titles()]
    if absent:
        raise RuntimeError("EXPECTED PAGE MISSING " + ", ".join(absent))
    if not enable_marker():
        subprocess.run([str(app / "Contents/MacOS/recall"), "quit"], env=dict(os.environ, RECALL_DATA_DIR=str(data)), stdin=subprocess.DEVNULL, capture_output=True, timeout=60)
        time.sleep(3)
        if recall.poll() is None:
            recall.kill()
            time.sleep(2)
        marking = "always"
        launch("always")
        time.sleep(6)
    subprocess.run(["/usr/bin/killall", "NotificationCenter"], capture_output=True)
    time.sleep(6)
    note("library", (work / "filter-log.jsonl").read_text()[:200] if (work / "filter-log.jsonl").exists() else "missing")
    if modes in (["lists"], ["given"]):
        if modes == ["given"]:
            note("before", lists_tool())
            note("given", lists_tool(secret_from, secret_to))
        time.sleep(130)
        three_settings(modes == ["given"])
        if modes == ["given"]:
            settings([])
            control(marking, False)
            notes.line("page|Poplar tray plan|DDEEDD|poplar tray plan|One board and two handles.|Oil it on Sunday.")
            time.sleep(12)
            notes.line("page|Chat about the plan|FFFFFF|Chat about the plan|Morning: the draft looks fine.")
            time.sleep(36)
            found = json.loads(ask("/v1/timeline", since=stamp(time.time() - 60), until=stamp(time.time()), limit=50) or b"{}").get("entries") or []
            result["seeded"] += [[row.get("app"), row.get("windowTitle"), row.get("startedAt"), row.get("endedAt")] for row in found]
            note("given to the recent page", lists_tool(secret_from, secret_to))
            scene("list-recent", "0 late", recent)
        modes = []
    if modes == ["again"]:
        again()
        modes = []
    darkens = "dark" in modes
    breaking = "breaks" in modes
    every = {"still": still, "normal": normal, "dwell": dwell, "fast": fast, "refused": refused, "opened": opened, "timeline": timeline, "pages": pages, "moved": moved, "resumes": resumes, "half": half, "rest": rest, "wander": wander}
    for asked in [m for m in modes if m not in ("dark", "breaks")]:
        how, _, chosen = asked.partition(":")
        how = how.replace("-", " ")
        for name, script in [(n, every[n]) for n in (chosen.split("+") if chosen else [n for n in every if n not in ("opened", "timeline", "pages", "moved", "resumes", "half", "rest", "wander")])]:
            usual = marking
            if name == "resumes":
                marking = "always"
                control("always")
                time.sleep(3)
            try:
                scene(name, how, script)
            except Exception as error:
                note("scene", name, how, repr(error)[:300])
                close()
            if result["scenes"] and result["scenes"][-1]["name"] == name:
                finish_part(result["scenes"][-1])
            if marking != usual:
                marking = usual
                control(usual)
    if breaking:
        try:
            scene("breaks", "0 late", breaks)
        except Exception as error:
            note("scene breaks", repr(error)[:300])
        finish_part(result["scenes"][-1])
    if darkens:
        go_dark()
    mode("0 late")
    time.sleep(16)
    for this in result["scenes"]:
        finish_part(this)
except Exception as error:
    note("stopped", repr(error)[:500])
    say("STOPPED EARLY", str(error)[:300])
    snap("stopped")
finally:
    result["status"] = status()
    try:
        since = datetime.datetime.fromtimestamp(began).strftime("%Y-%m-%d %H:%M:%S")
        found = subprocess.run(["/usr/bin/log", "show", "--style", "compact", "--start", since, "--predicate", 'subsystem == "io.github.harsha0912.recall"'], capture_output=True, text=True, timeout=240)
        result["log"] = [line[:260] for line in found.stdout.splitlines() if "visual" in line or "marking" in line][-3000:]
    except Exception as error:
        note("log", repr(error)[:200])
    if (work / "filter-log.jsonl").exists():
        result["filter"] = [json.loads(line) for line in (work / "filter-log.jsonl").read_text().splitlines()]
        took = [round(r["done"] - r["asked"], 1) for r in result["filter"] if "done" in r]
        say("FILTER changes", len(took), "longest", max(took or [0]))
    if recall and recall.poll() is None:
        recall.kill()
    for talk in (notes, secret, drive):
        if talk:
            talk.process.kill()
    (work / f"result-{label}.json.gz").write_bytes(gzip.compress(json.dumps(result).encode()))
    say("RUN DONE", label, "minutes", round((time.time() - began) / 60, 1))
