"""Speaks made-up remarks over made-up pages on a throwaway cloud Mac and writes down what the test app saved. The voice comes through the Mac's own sound."""
import array, calendar, json, math, os, pathlib, plistlib, queue, random, re, subprocess, sys, threading, time, urllib.parse, urllib.request, wave

if os.environ.get("RECALL_CLOUD_JOB") != "1" or pathlib.Path.home().name != "lume":
    sys.exit("Only for a throwaway cloud Mac.")
WORK, SAMPLING, TURN, DEADLINE = pathlib.Path(sys.argv[1]), sys.argv[2], int(sys.argv[3]), float(sys.argv[4])
SPEC = WORK / "remarks.json"
PLAN = json.loads(SPEC.read_text())
APP, BOARD, DATA, PORT = WORK / "Recall.app/Contents/MacOS", WORK / "board", WORK / "data", 41773
RATE, STEP, VOICES = 48000, 480, ["Samantha", "Daniel", "Karen", "Moira", "Tessa"]
CLIP = "Pour the water slowly and close to the ground. Wet leaves can get spots. A young plant needs a little every day. An older one needs more, but only twice a week."
ENV = dict(os.environ, RECALL_DATA_DIR=str(DATA), RECALL_MODELS_DIR=str(WORK / "models"), RECALL_KEYCHAIN_SERVICE="crashtest.demo", RECALL_TEST_HOOKS="1")
children, problems, made, sound = [], [], {}, {}


def say(*words):
    print(*words, flush=True)


def trouble(where, error):
    problems.append(f"{where}: {type(error).__name__} {error}"[:300])
    say("  TROUBLE", problems[-1])


def run(*command, env=None, limit=60):
    try:
        done = subprocess.run([str(word) for word in command], env=env, stdin=subprocess.DEVNULL, capture_output=True, text=True, errors="replace", timeout=limit)
        return done.returncode, (done.stdout + done.stderr).strip()
    except subprocess.TimeoutExpired:
        return None, f"no answer in {limit} s"


def spawn(log, *command, env=None):
    with open(log, "w") as out:
        children.append(subprocess.Popen([str(word) for word in command], env=env, stdin=subprocess.DEVNULL, stdout=out, stderr=out))
    return children[-1]


def end(child):
    if child.poll() is None:
        child.terminate()
        try:
            child.wait(8)
        except subprocess.TimeoutExpired:
            child.kill()


def utc(moment):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(moment))


def local(moment):
    return time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(moment))


def unix(text):
    whole, _, part = text.rstrip("Z").partition(".")
    return calendar.timegm(time.strptime(whole, "%Y-%m-%dT%H:%M:%S")) + (float("0." + part) if part else 0)



def level(samples):
    return 20 * math.log10(max(math.sqrt(sum(one * one for one in samples) / max(len(samples), 1)), 1e-9))


def spoken(samples):
    levels = [level(samples[at:at + STEP]) for at in range(0, len(samples) - STEP + 1, STEP)]
    limit = max(levels) - 35
    loud = [index for index, one in enumerate(levels) if one > limit]
    return levels, limit, loud[0], loud[-1] + 1


def with_pauses(samples, extra):
    levels, limit, first, last = spoken(samples)
    holes, began = [], None
    for index in range(first, last + 1):
        quiet = index < last and levels[index] <= limit
        if quiet and began is None:
            began = index
        if not quiet and began is not None:
            if index - began >= 9:
                holes.append((index - began, (began + index) // 2 * STEP))
            began = None
    result, at = array.array("f"), 0
    for (_, place), seconds in zip(sorted(sorted(holes, reverse=True)[:len(extra)], key=lambda one: one[1]), extra):
        result.extend(samples[at:place])
        result.extend(array.array("f", bytes(4 * int(seconds * RATE))))
        at = place
    result.extend(samples[at:])
    return result


def loudness(samples, wanted):
    levels, limit, _, _ = spoken(samples)
    power = [10 ** (one / 10) for one in levels if one > limit]
    gain = 10 ** ((wanted - 10 * math.log10(sum(power) / len(power))) / 20)
    gain = min(gain, 0.98 / max(abs(one) for one in samples))
    return array.array("f", (one * gain for one in samples))


def voiced(name, voice, text, rate=None):
    pace = ["-r", rate] if rate else []
    run("/usr/bin/say", "-v", voice, *pace, "-o", WORK / f"{name}.aiff", text)
    run("/usr/bin/afconvert", "-f", "WAVE", "-d", f"LEI16@{RATE}", "-c", "1", WORK / f"{name}.aiff", WORK / f"{name}.wav")
    with wave.open(str(WORK / f"{name}.wav")) as file:
        whole = array.array("h", file.readframes(file.getnframes()))
    if not whole or max(map(abs, whole)) < 300:
        raise RuntimeError(f"{name}: the voice {voice} is silent")
    return array.array("f", (one / 32768 for one in whole))


def store(key, samples, first=None, last=None):
    if first is None:
        _, _, first, last = spoken(samples)
    path = WORK / f"play-{key}.wav"
    with wave.open(str(path), "wb") as file:
        file.setparams((1, 2, RATE, 0, "NONE", ""))
        file.writeframes(array.array("h", (int(max(-1, min(1, one)) * 32767) for one in samples)).tobytes())
    made[key] = {"path": path, "first": first * STEP / RATE, "last": last * STEP / RATE}


def make(remark, voice, other):
    text, wanted, key = remark["text"], remark.get("rate"), remark["id"]
    samples, asked = voiced(key, voice, text, wanted), wanted
    for _ in range(3 if wanted else 0):
        _, _, first, last = spoken(samples)
        real = len(text.split()) / ((last - first) * STEP / RATE) * 60
        if abs(real - wanted) <= 0.05 * wanted:
            break
        asked = round(asked * wanted / real)
        samples = voiced(key, voice, text, asked)
    _, _, first, last = spoken(samples)
    samples = samples[max(0, first * STEP - RATE // 10):last * STEP + RATE * 3 // 20]
    if not wanted:
        samples = with_pauses(samples, [0.7 if key == 2 else 0.3] * text.count(","))
    samples = loudness(samples, -40.0 if key == 8 else -28.0)
    if remark["kind"] != "video":
        return store(key, samples)
    _, _, first, last = spoken(samples)
    clip = loudness(voiced("clip", other, CLIP), -28.0)
    gain, begin = 10 ** (-15 / 20), 6 * RATE
    mixed = array.array("f", (clip[at % len(clip)] * gain for at in range(9 * RATE + last * STEP)))
    for at, one in enumerate(samples[:len(mixed) - begin]):
        mixed[begin + at] += one
    store(key, mixed, 6 * RATE // STEP + first, 6 * RATE // STEP + last)


def play(key, at=None):
    one = made[key]
    at = max(at or 0, time.time() + 0.4 + one["first"])
    if sound["way"] == "app":
        said = sound["app"].ask(f"play {at - one['first']:.4f} {one['path']}").split()
        if said[0] != "BEGINS":
            raise RuntimeError(" ".join(said))
        began = float(said[1])
    else:
        time.sleep(max(0, at - one["first"] - time.time()))
        began = time.time()
        spawn(WORK / "afplay.log", "/usr/bin/afplay", one["path"])
    start, stop = began + one["first"], began + one["last"]
    time.sleep(max(0, stop - time.time()))
    return start, stop



class Talker:
    def __init__(self, name, *command, env=None):
        self.child = subprocess.Popen([str(word) for word in command], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=open(WORK / f"{name}.log", "w"), text=True, env=env)
        children.append(self.child)
        self.lines, self.lock = queue.Queue(), threading.Lock()
        threading.Thread(target=self.read, daemon=True).start()

    def read(self):
        for line in self.child.stdout:
            self.lines.put(line.strip())
        self.lines.put(None)

    def next(self, limit):
        line = self.lines.get(timeout=limit)
        if line is None:
            raise EOFError("the program ended")
        return line

    def ask(self, words, limit=15):
        with self.lock:
            while not self.lines.empty():
                self.lines.get_nowait()
            self.child.stdin.write(words + "\n")
            self.child.stdin.flush()
            return self.next(limit)


class Memory:
    number, talker = 0, None

    def send(self, method, params):
        self.number += 1
        reply = json.loads(self.talker.ask(json.dumps({"jsonrpc": "2.0", "id": self.number, "method": method, "params": params}), 40))
        if reply.get("id") != self.number or "result" not in reply:
            raise ValueError(json.dumps(reply)[:300])
        return reply["result"]

    def call(self, tool, **arguments):
        try:
            if self.talker is None:
                self.talker = Talker("mcp", APP / "recall", "mcp", env=ENV)
                self.send("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "remarks", "version": "1"}})
                self.talker.child.stdin.write(json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}) + "\n")
                self.talker.child.stdin.flush()
            result = self.send("tools/call", {"name": tool, "arguments": arguments})
        except (EOFError, OSError, queue.Empty, ValueError):
            if self.talker:
                end(self.talker.child)
            self.talker = None
            raise
        text = "".join(part.get("text", "") for part in result.get("content", []))
        if result.get("isError"):
            raise ValueError(text[:300])
        return json.loads(text)


class Stage:
    def __init__(self, display):
        self.switches = []
        self.shown, self.boards, self.place, self.turn = None, {}, (900.0, 60.0), 0
        self.mouse = Talker("mouse", BOARD, "mouse")
        for remark in PLAN["remarks"]:
            key = self.key(remark)
            if key not in self.boards:
                app = WORK / ("board-a.app" if len(self.boards) % 2 == 0 else "board-b.app") / "Contents/MacOS/Board"
                self.boards[key] = Talker(f"board-{key}", app, "board", SPEC, key, display, remark["page"] if key != remark["page"] else 0)
                if self.boards[key].next(30) != "READY":
                    raise RuntimeError(f"page {key} didn't start")

    def key(self, remark):
        return (remark.get("click") or {}).get("page_before", remark["page"])

    def tell(self, remark, words):
        return self.boards[self.key(remark)].ask(words)

    def show(self, remark):
        key, before = self.key(remark), self.shown
        if before == key:
            return
        self.tell(remark, "show")
        self.shown = key
        self.switches.append(round(time.time(), 1))
        if before:
            self.boards[before].ask("hide")
        for _ in range(5):
            if self.tell(remark, "front").endswith(" 1"):
                return
            time.sleep(0.1)
        x, y = self.tell(remark, "corner").split()[1:]
        self.mouse.ask(f"click {x} {y}")
        time.sleep(0.2)
        if not self.tell(remark, "front").endswith(" 1"):
            raise RuntimeError("the page isn't in front")

    def point(self, remark):
        self.place = (24.0, 500.0)
        if remark.get("point"):
            x, y, *box = map(float, self.tell(remark, f"where {remark['point']}").split()[1:])
            self.place, remark["pointer_at"], remark["button_box"] = (x, y), [x, y], box
        self.nudge()

    def click(self, remark):
        x, y = map(float, self.tell(remark, f"where {remark['click']['button']}").split()[1:3])
        self.place = (x, y)
        self.mouse.ask(f"click {x} {y}")
        time.sleep(0.3)
        _, count, at, page = self.tell(remark, "clicks").split()
        remark["clicked"] = float(at) if int(count) else None
        if not int(count) or int(page) != remark["page"]:
            raise RuntimeError(f"the click didn't arrive, clicks {count}, page {page}")

    def nudge(self):
        self.turn += 1
        self.mouse.ask(f"move {self.place[0] + self.turn % 3} {self.place[1]}")


def events_of(remark, stage):
    at = remark["at"]
    found = [(at - remark.get("shown", 5), "page", lambda: stage.show(remark)), (at - min(1.5, remark.get("shown", 5) / 2), "mouse", lambda: stage.point(remark))]
    if remark.get("click"):
        found.append((at + remark["click"]["at"], "click", lambda: stage.click(remark)))
    small = remark.get("small")
    if small:
        moment, turn = small["first"], 0
        while moment <= small["last"]:
            found.append((at + moment, "small", lambda title=small["titles"][turn % 3]: stage.tell(remark, f"small {title}")))
            moment, turn = moment + small["every"], turn + 1
        found.append((at + moment, "small", lambda: stage.tell(remark, "no small")))
        found.append((at + 4, "window", lambda: stage.tell(remark, "open Plant Details")))
    return found


def run_events(zero, stage, over):
    events = sorted(((*event, remark) for remark in PLAN["remarks"] for event in events_of(remark, stage)), key=lambda event: event[0])
    nudged = time.time()
    while events and not over.is_set():
        if zero + events[0][0] > time.time():
            time.sleep(min(0.05, max(0.005, zero + events[0][0] - time.time())))
            if time.time() - nudged > 3:
                nudged = time.time()
                try:
                    stage.nudge()
                except Exception as error:
                    trouble("mouse", error)
            continue
        moment, what, act, remark = events.pop(0)
        try:
            act()
        except Exception as error:
            trouble(f"{what} of {remark['id']}", error)
            remark.setdefault("failed_parts", []).append(what)


def speak(zero):
    before = None
    for remark in PLAN["remarks"]:
        try:
            start = before + remark["after_previous"] if "after_previous" in remark and before else zero + remark["at"]
            time.sleep(max(0, start - made[remark["id"]]["first"] - 1 - time.time()))
            remark["began"], remark["ended"] = play(remark["id"], start)
            before = remark["ended"]
            say(f"  SPOKEN {remark['id']} at {remark['began'] - zero:.1f} s for {remark['ended'] - remark['began']:.1f} s")
        except Exception as error:
            before, remark["failed"] = None, f"{type(error).__name__} {error}"
            trouble(f"speech {remark['id']}", error)


def place_change(passed):
    remarks, change = PLAN["remarks"], 300 - passed
    last = next(remark for remark in remarks if remark["kind"] == "change")
    while change < 140:
        change += 300
    last["at"] = round(change - 1, 1)
    before = [remark for remark in remarks if remark is not last]
    later = [remark for remark in before if remark["at"] > last["at"] - 22]
    if later and "after_previous" in later[0]:
        later.insert(0, before[before.index(later[0]) - 1])
    move = last["at"] + 25 - later[0]["at"] if later else 0
    for remark in later:
        remark["at"] = round(remark["at"] + move, 1)
    remarks.sort(key=lambda remark: remark["at"])
    say("PLAN", [(remark["id"], remark["at"]) for remark in remarks])



def state():
    try:
        return json.loads((DATA / "app-status.json").read_text())
    except (OSError, ValueError):
        return {}


def lines(start):
    return next((line.replace("\n", " ")[:330] for line in state().get("sources") or [] if line.startswith(start)), f"{start}: nothing said")


def plain(text):
    return " " + " ".join(re.findall(r"[a-z0-9']+", text.lower().replace("-", " "))) + " "


def note(remark, kind, page, whole):
    seen = remark.setdefault(kind, [])
    one = {"at": round(time.time(), 1), "whole": whole, "answer": page}
    if seen and not seen[-1]["whole"]:
        seen[-1] = one
    elif len(seen) < 2:
        seen.append(one)
    else:
        seen[1] = one


def near(page, remark, before, after):
    kept = [entry for entry in page["entries"] if unix(entry["startedAt"]) <= remark["ended"] + after and unix(entry.get("endedAt") or entry["startedAt"]) >= remark["began"] - before]
    wanted = ("kind", "stream", "startedAt", "endedAt", "windowTitle", "text")
    return {"entries": [{key: (entry[key][:600] if isinstance(entry[key], str) else entry[key]) for key in wanted if key in entry} for entry in kept]}


def fetch_words(memory, remark):
    page = near(memory.call("get_transcript", since=utc(remark["began"] - 15), limit=200), remark, 6, 9)
    text, own = plain(" ".join(entry["text"] for entry in page["entries"])), []
    for entry in page["entries"]:
        if unix(entry["startedAt"]) >= remark["began"] - 2 and any(plain(way) in plain(entry["text"]) for wanted in remark["important"] for way in wanted.split("|")):
            own.append(unix(entry["startedAt"]))
    if own:
        remark["said_at"] = min(own)
    whole = all(any(plain(way) in text for way in wanted.split("|")) for wanted in remark["important"])
    note(remark, "words", page, whole)
    if whole:
        remark.setdefault("words_after", round(time.time() - remark["ended"], 1))


def fetch_screen(memory, remark):
    page = near(memory.call("get_timeline", since=utc(remark["began"] - 6), until=utc(remark["ended"] + 6), limit=200), remark, 6, 6)
    page["entries"] = [entry for entry in page["entries"] if entry.get("kind") == "screen"]
    whole = any(all(plain(wanted) in plain((entry.get("windowTitle") or "") + " " + entry["text"]) for wanted in remark["screen"]) for entry in page["entries"])
    note(remark, "screen_text", page, whole)
    if whole:
        remark.setdefault("screen_after", round(time.time() - remark["ended"], 1))


def fetch_picture(remark, moment, name):
    file = WORK / f"picture-{remark['id']}-{name}.png"
    code, said = run(APP / "recall", "frame", "--at", local(moment), "--out", file, env=ENV)
    entry = {"at": round(time.time(), 1), "asked": int(moment), "display": "main", "pointer": None}
    remark.setdefault("frames_asked", {}).setdefault(name, []).append(entry)
    saved = re.search(r"Saved the frame from ([0-9-]+ [0-9:]+)", said)
    if code != 0 or not saved:
        entry["error"] = said[:160]
        return
    entry["taken"] = time.mktime(time.strptime(saved[1], "%Y-%m-%d %H:%M:%S"))
    pages = [int(word) for word in run(BOARD, "look", file)[1].split()[1:] if word.isdigit()]
    entry["pages"], entry["page"] = pages, remark["page"] if remark["page"] in pages else next(iter(pages), None)
    if remark.get("pointer_at"):
        x, y = remark["pointer_at"]
        found = run(BOARD, "pointer", file, x + 1, y, sound["width"])[1].split()
        if len(found) > 1:
            entry["dark"] = round(float(found[1]), 3)
            entry["pointer"] = entry["dark"] >= 0.07
            if name == "said" and len(found) > 4:
                remark["drawn"] = found[4]
    if remark["page"] in pages and abs(entry["taken"] - remark["began"]) <= 3:
        remark.setdefault(f"{name}_after", round(time.time() - remark["ended"], 1))


def due(remark, kind, every, limit):
    now, ended = time.time(), remark.get("ended")
    if not ended or now - ended > limit or now - remark.get(f"asked_{kind}", 0) < every:
        return False
    remark[f"asked_{kind}"] = now
    return True


def watch(memory, over):
    while not over.is_set():
        for remark in PLAN["remarks"]:
            try:
                if "words_after" not in remark and due(remark, "words", 1, 180):
                    fetch_words(memory, remark)
                if "screen_after" not in remark and due(remark, "screen", 4, 180):
                    fetch_screen(memory, remark)
            except Exception as error:
                trouble(f"asking about {remark['id']}", error)
        time.sleep(0.2)


def watch_pictures(over):
    while not over.is_set():
        for remark in PLAN["remarks"]:
            if "said_after" in remark or not due(remark, "picture", 5 if time.time() - remark.get("ended", 0) < 30 else 15, 400):
                continue
            try:
                fetch_picture(remark, remark.get("said_at", remark["began"]), "said" if "said_at" in remark else "real")
            except Exception as error:
                trouble(f"picture {remark['id']}", error)
        time.sleep(0.5)


def is_done(remark):
    if "failed" in remark:
        return True
    age = time.time() - remark.get("ended", time.time())
    return (age > 180 or ("words_after" in remark and "screen_after" in remark)) and ("ended" in remark) and (age > 370 or "said_after" in remark)


def reasons(begin, stop):
    text = run("/usr/bin/log", "show", "--style", "compact", "--start", local(begin), "--end", local(stop + 1), "--predicate", 'subsystem == "io.github.harsha0912.recall" AND category == "visual"', limit=90)[1]
    counts = {"released": sum(int(count) for count in re.findall(r"(\d+) released", text))}
    for dropped in re.findall(r"dropped \(([^)]*)\)", text):
        for count, why in re.findall(r"(\d+) ([^,]+)", dropped):
            counts[why.strip()] = counts.get(why.strip(), 0) + int(count)
    return counts


def saved_pictures(since):
    log = WORK / "server.log"
    server = spawn(log, APP / "recall", "server", "run", "--port", PORT, env=ENV)
    token = run(APP / "recall", "server", "token", "--show", env=ENV)[1].splitlines()[-1].strip()
    for _ in range(60):
        if "Listening" in log.read_text():
            break
        time.sleep(0.3)
    times, begin = set(), since
    try:
        while begin < time.time():
            words = urllib.parse.urlencode({"since": utc(begin - 1), "until": utc(begin + 121), "limit": 1000})
            request = urllib.request.Request(f"http://127.0.0.1:{PORT}/v1/frames?{words}", headers={"Authorization": f"Bearer {token}"})
            with urllib.request.urlopen(request, timeout=30) as answer:
                times.update(unix(row["capturedAt"]) for row in json.loads(answer.read())["frames"])
            begin += 120
    finally:
        end(server)
    return sorted(times)


def start_app():
    DATA.mkdir(mode=0o700)
    build = run("/usr/sbin/sysctl", "-n", "kern.osversion")[1]
    trial = {"steadySampling": SAMPLING == "on"}
    for name, content in (("lock-check.json", {"build": build, "learnedAt": "2026-12-22T00:00:00Z"}), ("config.json", {"visualRecord": {"maxFramesPerSecond": 1}, "server": {"port": PORT + 1}}), ("control.json", {"paused": False, "callMode": True, "visualRecordEnabled": True, "visualTrial": trial})):
        (DATA / name).write_text(json.dumps(content))
        (DATA / name).chmod(0o600)
    app = spawn(WORK / "app.log", APP / "RecallApp", env=ENV)
    time.sleep(8)
    for title in ("Start recording", "Done"):
        for _ in range(15):
            said = run(BOARD, "press", app.pid, title)[1]
            if said.endswith(" 0"):
                break
            time.sleep(2)
        say(" ", said)
        time.sleep(2)
    return app


def hear_hello(memory):
    began = time.time()
    while "system recording" not in lines("Audio") and time.time() - began < 90:
        time.sleep(1)
    say("  SOUND", lines("Audio"), f"after {time.time() - began:.0f} s")
    for way in ("afplay",) * 6:
        sound["way"] = way
        start, stop = play("hello")
        while time.time() - stop < 30:
            try:
                text = " ".join(entry["text"] for entry in memory.call("get_transcript", since=utc(start - 5), limit=50)["entries"])
                if sum(plain(word) in plain(text) for word in ("morning", "test", "microphone")) >= 2:
                    say(f"  HELLO heard through {way}, {time.time() - stop:.1f} s after its end: {text[:120]!r}")
                    return
            except Exception as error:
                trouble("hello", error)
            time.sleep(1)
        say(f"  HELLO not heard through {way}:", lines("Audio"))
    raise RuntimeError("the test sentence never arrived, so nothing after it would count")


def prepare():
    say(run(BOARD, "access")[1])
    there = run("/usr/bin/say", "-v", "?")[1]
    usable = [one for one in VOICES if re.search(rf"^{one}\s", there, re.M)]
    voice = usable[TURN % len(usable)]
    other = next(one for one in usable if one != voice)
    store("hello", loudness(voiced("hello", voice, "Good morning. This is a short test of the microphone."), -28.0))
    for remark in PLAN["remarks"]:
        make(remark, voice, other)
    for name in ("board-a", "board-b", "voice"):
        folder = WORK / f"{name}.app/Contents"
        (folder / "MacOS").mkdir(parents=True)
        (folder / "MacOS/Board").write_bytes(BOARD.read_bytes())
        (folder / "MacOS/Board").chmod(0o755)
        (folder / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": f"test.example.{name.replace('-', '')}", "CFBundleName": name, "CFBundleExecutable": "Board", "CFBundlePackageType": "APPL"}))
        run("/usr/bin/codesign", "-f", "-s", "-", WORK / f"{name}.app")
    code, text = run(APP / "recall", "transcribe", WORK / "play-hello.wav", env=dict(ENV, RECALL_DATA_DIR=str(WORK / "model-data")), limit=420)
    say("MODEL", code, text[-160:].replace("\n", " "))
    _, number, width, height, pixels = run(BOARD, "main")[1].split()
    sound["width"], sound["app"] = float(width), Talker("voice", WORK / "voice.app/Contents/MacOS/Board", "voice")
    sound["app"].next(20)
    say("VOICE", voice, "DISPLAY", number, width, height, pixels)
    return voice, number


def main():
    voice, display = prepare()
    stage = Stage(display)
    app = start_app()
    began = time.time()
    while not re.search(r" [1-9]\d* frames? kept", lines("Visual record")):
        if time.time() - began > 120 or app.poll() is not None:
            raise RuntimeError("no first picture: " + lines("Visual record"))
        time.sleep(0.5)
    first = time.time()
    say("FIRST PICTURE", utc(first), lines("Visual record"))
    memory, over = Memory(), threading.Event()
    hear_hello(memory)
    zero = time.time()
    place_change(zero - first)
    workers = [threading.Thread(target=work, args=words, daemon=True) for work, words in ((run_events, (zero, stage, over)), (speak, (zero,)), (watch, (memory, over)), (watch_pictures, (over,)))]
    for worker in workers:
        worker.start()
    while time.time() < DEADLINE and not all(is_done(remark) for remark in PLAN["remarks"]):
        time.sleep(1)
        if app.poll() is not None:
            trouble("the app", RuntimeError(f"ended by itself, code {app.poll()}"))
            break
    cut = time.time() >= DEADLINE
    over.set()
    for worker in workers[2:]:
        worker.join(60)
    steady = json.loads((DATA / "control.json").read_text()).get("visualTrial")
    say("AT THE END", "cut by the time limit" if cut else "all fetched", "|", lines("Audio"), "|", lines("Visual record"), "|", steady)
    for remark in PLAN["remarks"]:
        if "ended" not in remark:
            continue
        for what, act in (("words", lambda: fetch_words(memory, remark)), ("screen", lambda: fetch_screen(memory, remark)), ("said", lambda: fetch_picture(remark, remark.get("said_at", remark["began"]), "said")), ("real", lambda: fetch_picture(remark, remark["began"], "real")), ("log", lambda: remark.update(frames=reasons(remark["began"] - 3, remark["ended"] + 3)))):
            try:
                act()
            except Exception as error:
                trouble(f"last {what} {remark['id']}", error)
    pictures, dropped, audio = [], {}, ""
    try:
        dropped = reasons(first, time.time())
        pictures = saved_pictures(first)
        audio = next((line for line in state().get("sources") or [] if "audio hold" in line), "")[:300]
    except Exception as error:
        trouble("the list of pictures", error)
    say("  PICTURES", len(pictures), "holes over 3 s (from, length):", [(round(a - zero, 1), round(b - a, 1)) for a, b in zip(pictures, pictures[1:]) if b - a > 3])
    say("  LOG, whole run", dropped)
    say("  SOUND HOLD", audio)
    shaped = []
    for remark in PLAN["remarks"]:
        failed = remark.get("failed") or (None if "ended" in remark else "not spoken")
        bad = [part for part in remark.get("failed_parts", []) if part in ("page", "click")]
        shaped.append({"id": remark["id"], "start": remark.get("began", 0), "end": remark.get("ended", 0), "test_failed": failed or (f"the {bad[0]} failed" if bad else None),
                       "transcript": [{"at": one["at"], "answer": one["answer"]} for one in remark.get("words", [])], "timeline": [{"at": one["at"], "answer": one["answer"]} for one in remark.get("screen_text", [])],
                       "frames": remark.get("frames_asked", {}), "failed_parts": remark.get("failed_parts", []), "log": remark.get("frames"), **{key: remark.get(key) for key in ("pointer_at", "button_box", "clicked", "at")}})
        words = remark["words"][-1]["answer"]["entries"] if remark.get("words") else []
        asked = (remark.get("frames_asked") or {}).get("said", [{}])[-1]
        say(f"  {remark['id']} words after {remark.get('words_after')} screen after {remark.get('screen_after')} picture after {remark.get('said_after')} | off {round(asked['taken'] - remark['began'], 1) if asked.get('taken') else asked.get('error')} pages {asked.get('pages')} dark {asked.get('dark')} | {' '.join(entry['text'] for entry in words)[:170]!r}")
    result = {"run": f"grok-{SAMPLING}-{TURN}", "steady": SAMPLING == "on", "macos": run("/usr/bin/sw_vers", "-productVersion")[1], "monitors": 1, "voice": voice, "way": "the Mac's own sound, Call Mode, " + sound["way"], "zero": zero, "first": first, "cut": cut, "problems": problems, "remarks": shaped, "pictures": {"main": [round(one, 1) for one in pictures]}, "dropped": dropped, "switches": stage.switches}
    for remark in PLAN["remarks"]:
        for row in remark.get("drawn", "").split("/")[4:14]:
            if row:
                say(f"DRAWN {remark['id']} {row[18:44]}")
    result["holes"] = [[round(a, 1), round(b, 1)] for a, b in zip(pictures, pictures[1:]) if b - a > 3]
    result["count"], result["pictures"] = len(pictures), {}
    for one in shaped:
        one["frames"] = {name: [asks[-1]] + [ask for ask in asks[:-1] if ask.get("page") == asks[-1].get("page") and ask.get("taken") == asks[-1].get("taken")][:1] for name, asks in one["frames"].items() if asks}
        for lists in ("transcript", "timeline"):
            for answer in one[lists]:
                for entry in answer["answer"]["entries"]:
                    entry["text"] = entry["text"][:200]
                    if lists == "timeline":
                        entry.pop("stream", None)
    text = json.dumps(result, separators=(",", ":"), default=str)
    say("CHARACTERS", len(text))
    for at in range(0, len(text), 380):
        say("RUN|" + text[at:at + 380])
    say("QUIT ON PURPOSE", int(time.time()))
    run(APP / "recall", "quit", env=ENV)
    try:
        app.wait(30)
        say("QUIT code", app.returncode)
    except subprocess.TimeoutExpired:
        say("QUIT took over 30 s")


if __name__ == "__main__":
    code = 1
    try:
        main()
        code = 0
    except Exception as error:
        trouble("the run", error)
        say("  STATUS", state().get("sources"))
    finally:
        for child in children:
            end(child)
    say("PROBLEMS", len(problems), "DEMO EXIT", code)
    sys.exit(code)
