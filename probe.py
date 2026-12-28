import base64, collections, datetime, json, os, pathlib, plistlib, queue, random, re, subprocess, sys, threading, time

work, app, plan, deadline = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), sys.argv[3], float(sys.argv[4])
RUN = int(os.environ.get("RUN") or 1)
dice = random.Random(1000 + RUN)
tool, hands = app / "Contents/MacOS/recall", work / "pages"
data = work / "data"
env = dict(os.environ, RECALL_DATA_DIR=str(data), RECALL_MODELS_DIR=str(work / "models"), RECALL_KEYCHAIN_SERVICE="invalid.recall.probe.one")
PATIENCE, EVERY = 120, 2.0
TOPICS = [
    ("keeps the garden gate from squeaking", "What stops the noisy door outside?"),
    ("dries wet hiking boots overnight", "How do I get soaked shoes ready by morning?"),
    ("sorts family photos by the year they were taken", "What puts old pictures in order of time?"),
    ("warns when the freezer door stays open", "What tells me the ice box isn't shut?"),
    ("waters the tomatoes while nobody is home", "What looks after vegetables during a trip?"),
    ("reads bedtime stories to small children", "What tells tales to kids at night?"),
    ("finds the cheapest train to the coast", "How do I travel to the sea for little money?"),
    ("cleans coffee stains from white shirts", "What removes brown spots from clothes?"),
    ("counts the birds that visit the balcony", "What keeps track of feathered guests?"),
    ("tunes an old piano in ten minutes", "What gets a keyboard instrument in key?"),
    ("folds paper boats without any help", "What makes little ships from sheets?"),
    ("charges bicycle lamps from sunlight", "What powers bike lights with solar energy?"),
    ("shows which bridge is closed for repairs", "How do I learn that a river crossing is shut?"),
    ("mixes paint to match a faded wall", "What gets the right color for an old room?"),
    ("wakes heavy sleepers with the smell of toast", "What gets people out of bed using food?"),
    ("measures how much snow is on the roof", "What checks the winter load on a house?"),
    ("teaches parrots to say good morning", "What trains talking birds to greet people?"),
    ("repairs cracked phone screens with glue", "What fixes broken glass on a mobile?"),
    ("plans a menu from leftovers in the fridge", "What cooks with food that's still there?"),
    ("hides cables behind the bookshelf", "What makes wires at home invisible?"),
    ("translates road signs while driving abroad", "What explains traffic boards in other countries?"),
    ("cuts hedges into the shape of animals", "What trims bushes to look like creatures?"),
    ("polishes silver spoons in one minute", "What makes shiny cutlery fast?"),
    ("tells campers when a storm is near", "What warns people in tents about bad weather?"),
    ("keeps bread fresh for nine days", "How does a loaf stay soft for over a week?"),
    ("maps every bench in the city park", "Where can I look up places to sit outdoors?"),
    ("turns old jeans into sturdy bags", "What reuses worn trousers to carry things?"),
    ("answers the door when hands are full", "What opens for me while I hold shopping?"),
]
LINES = ["The team meets again on Thursday.", "Please add your notes below this list.", "Nothing else changed since last week.", "The next review is planned for spring.", "Two people asked for a printed copy.", "Shipping takes about four days.", "The old manual stays online until summer.", "Questions go to the front desk."]
THINGS = [("copper", "lantern"), ("velvet", "curtain"), ("marble", "bathtub"), ("bamboo", "ladder"), ("wooden", "wagon"), ("purple", "blanket"), ("plastic", "bucket"), ("golden", "trophy"), ("crystal", "bottle"), ("leather", "saddle"), ("yellow", "bicycle"), ("cotton", "pillow"), ("silver", "kettle"), ("orange", "helmet"), ("broken", "violin"), ("striped", "umbrella"), ("frozen", "pumpkin"), ("rusty", "hammer")]
PLACES = ["harbor", "kitchen", "garden", "mountain", "island", "airport", "library", "museum", "hospital", "stadium", "bakery", "theater", "castle", "village", "factory", "chapel", "market", "tunnel"]
TALK = ["We went through the whole list again this morning", "nobody had a better idea for the second week", "the budget stays the same until the end of the year", "she wants to look at the numbers before we decide", "it took longer than anybody expected", "the weather was fine so most people came early", "he said the new schedule is easier to follow", "there are still a few questions about the money", "we can talk about the details after the break", "the older version worked but it was very slow", "most of the letters were answered on the same day", "I would rather wait than do the work twice", "they promised to send the report before the weekend", "the first group finished an hour ahead of time", "it helps when everybody writes down what they need"]


def say(*parts):
    print(*parts, flush=True)


def out(*args, limit=60):
    try:
        r = subprocess.run([str(a) for a in args], env=env, stdin=subprocess.DEVNULL, capture_output=True, text=True, errors="replace", timeout=limit)
        return (r.stdout + r.stderr).strip()
    except subprocess.TimeoutExpired:
        return "TIMED OUT"


def left():
    return deadline - time.time()


def stamp(moment):
    return datetime.datetime.fromtimestamp(moment, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def lines():
    try:
        return [one.replace("\n", " ") for one in json.loads((data / "app-status.json").read_text()).get("sources") or []]
    except (OSError, ValueError):
        return []


class Tools:
    def __init__(self):
        self.lock, self.number, self.took = threading.Lock(), 0, []
        self.start()

    def start(self):
        self.lines = queue.Queue()
        self.process = subprocess.Popen([str(tool), "mcp"], env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=open(work / "tools.log", "a"), text=True, bufsize=1)
        threading.Thread(target=self.read, args=(self.process.stdout, self.lines), daemon=True).start()
        self.ask("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "probe", "version": "1"}})
        self.process.stdin.write('{"jsonrpc":"2.0","method":"notifications/initialized"}\n')
        self.process.stdin.flush()

    @staticmethod
    def read(pipe, into):
        for line in pipe:
            into.put(line)
        into.put(None)

    def ask(self, method, params):
        self.number += 1
        number, until = self.number, time.time() + 30
        self.process.stdin.write(json.dumps({"jsonrpc": "2.0", "id": number, "method": method, "params": params}) + "\n")
        self.process.stdin.flush()
        while True:
            try:
                line = self.lines.get(timeout=max(0.01, until - time.time()))
            except queue.Empty:
                raise RuntimeError("no answer in 30 s")
            if line is None:
                raise RuntimeError("the command ended")
            answer = json.loads(line)
            if answer.get("id") == number:
                return answer

    def call(self, name, **arguments):
        with self.lock:
            began = time.time()
            answer = self.ask("tools/call", {"name": name, "arguments": arguments})
            self.took.append(time.time() - began)
        result = answer.get("result") or {}
        text = " ".join(one.get("text", "") for one in result.get("content", []))
        return ("ERROR " if result.get("isError") or "error" in answer else "") + (text or json.dumps(answer)[:200])


class Board:
    def __init__(self):
        folder = work / "Pages.app/Contents"
        (folder / "MacOS").mkdir(parents=True)
        (folder / "MacOS/Pages").write_bytes(hands.read_bytes())
        (folder / "MacOS/Pages").chmod(0o755)
        (folder / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": "test.example.pages", "CFBundleName": "Pages", "CFBundleExecutable": "Pages", "CFBundlePackageType": "APPL"}))
        out("/usr/bin/codesign", "-f", "-s", "-", work / "Pages.app")
        self.process = subprocess.Popen([str(folder / "MacOS/Pages"), "pages"], env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, bufsize=1)
        if self.process.stdout.readline().strip() != "READY":
            raise RuntimeError("the page program didn't start")
        self.number, self.behind = 0, 0

    def tell(self, what, *texts):
        self.number += 1
        coded = [base64.b64encode(text.encode()).decode() for text in texts]
        self.process.stdin.write(" ".join([what, str(self.number), *coded]) + "\n")
        self.process.stdin.flush()
        said = self.process.stdout.readline().split()
        self.behind += said[3] != "1"
        return float(said[2])

    def neutral(self):
        return self.tell("show", "Notes", "Nothing on this page.\nPlease wait for the next one.")


class Rounds:
    def __init__(self, tools):
        self.tools, self.open, self.done, self.errors, self.lock, self.stop = tools, [], [], collections.Counter(), threading.Lock(), False
        self.thread = threading.Thread(target=self.loop, daemon=True)
        self.thread.start()

    def add(self, case, answer, start, asks, about=None):
        one = {"case": case, "answer": answer, "start": start, "asks": asks, "found": {}, "about": about, "part": None}
        with self.lock:
            self.open.append(one)
        return one

    def look(self, one):
        for name, arguments in one["asks"].items():
            if name in one["found"]:
                continue
            try:
                text = self.tools.call(name, **arguments)
            except Exception as problem:
                self.errors[f"{name}: {problem}"[:120]] += 1
                return
            if text.startswith("ERROR"):
                self.errors[f"{name}: {text}"[:160]] += 1
            if re.search(r"(?<![\w.])" + re.escape(one["answer"]) + r"(?![\w]|\.\d)", text, re.I):
                one["found"][name] = round(time.time() - one["start"], 1)
            elif one["about"] and one["part"] is None and re.search(r"\b" + one["about"] + r"\b", text, re.I):
                one["part"] = round(time.time() - one["start"], 1)

    def loop(self):
        while not self.stop:
            began = time.time()
            with self.lock:
                now = list(self.open)
            for one in now:
                self.look(one)
                if len(one["found"]) == len(one["asks"]) or time.time() - one["start"] > PATIENCE:
                    with self.lock:
                        self.open.remove(one)
                        self.done.append(one)
                    say("ROUND", one["case"], one["answer"], " ".join(f"{name}={one['found'].get(name, 'none')}" for name in one["asks"]), f"other-words-at={one['part']}" if one["about"] else "")
            time.sleep(max(0.05, EVERY - (time.time() - began)))

    def wait(self, one, limit):
        until = time.time() + limit
        while time.time() < until and one in self.open:
            time.sleep(0.1)


used = set()


def product():
    while True:
        name = "".join(dice.choice(["bra", "vel", "tor", "mon", "kes", "dri", "pal", "zun", "fer", "lod"]) for _ in range(2)).capitalize() + dice.choice(["mex", "tik", "dal", "vor", "nix", "bun"])
        version = f"{dice.randint(2, 9)}.{dice.randint(11, 48)}.{dice.randint(2, 9)}"
        if name not in used and version not in used:
            used.update((name, version))
            return name, version


topics, things, places = TOPICS[:], THINGS[:], PLACES[:]
for one in (topics, things, places):
    dice.shuffle(one)
later = []


def page(case, board, rounds, seconds=None):
    name, version = product()
    topic, other = topics.pop() if topics else ("has a new handle", None)
    body = [f"Release notes, page {len(used) // 2}", *dice.sample(LINES, 3), f"{name} {version} {topic}.", *dice.sample(LINES, 3)]
    shown = board.tell("show", f"Release notes {len(used) // 2}", "\n".join(body))
    asks = {"search": {"q": name}, "ask": {"q": f"Which version of {name} did I just see?"}}
    one = rounds.add(case, version, shown, asks)
    later.append((version, shown, asks, other))
    if seconds:
        time.sleep(max(0, shown + seconds - time.time()))
    else:
        rounds.wait(one, 20)
    if case != "f":
        board.neutral()
        time.sleep(dice.uniform(3, 5))
    return one


def grown(board, rounds):
    page("f", board, rounds)
    name, version = product()
    added = board.tell("add", f"{name} {version} is new on this page.")
    one = rounds.add("f-line-added", version, added, {"search": {"q": name}, "ask": {"q": f"Which version of {name} did I just see?"}})
    rounds.wait(one, 45)
    board.neutral()
    time.sleep(dice.uniform(3, 5))


def spoken(text, name):
    import array, wave
    aiff, wav = work / f"{name}.aiff", work / f"{name}.wav"
    out("/usr/bin/say", "-v", ["Samantha", "Daniel", "Karen"][RUN % 3], "-o", aiff, text)
    if not aiff.exists() or aiff.stat().st_size < 5000:
        out("/usr/bin/say", "-o", aiff, text)
    out("/usr/bin/afconvert", "-f", "WAVE", "-d", "LEI16@22050", "-c", "1", aiff, wav)
    with wave.open(str(wav)) as sound:
        samples = array.array("h", sound.readframes(sound.getnframes()))
    limit = max(map(abs, samples)) * 0.02
    loud = [at for at in range(0, len(samples), 50) if abs(samples[at]) > limit]
    return samples[max(0, loud[0] - 400):loud[-1] + 400]


def sentence():
    (first, thing), place = things.pop(), places.pop()
    asks = {"get_transcript": {}, "search": {"q": f"{first} {thing}"}, "ask": {"q": f"What did I just hear about the {first} {thing}?"}}
    return f"The {first} {thing} goes to the {place} on Thursday", place, thing, asks


def play(samples, name):
    import wave
    file = work / f"{name}-out.wav"
    with wave.open(str(file), "wb") as sound:
        sound.setparams((1, 2, 22050, 0, "NONE", ""))
        sound.writeframes(samples.tobytes())
    began = time.time()
    subprocess.run(["/usr/bin/afplay", str(file)], stdin=subprocess.DEVNULL, timeout=120)
    ended = time.time()
    return max(began, ended - len(samples) / 22050), ended


def talk(case, rounds):
    text, place, thing, asks = sentence()
    began, ended = play(spoken(text, "one"), "one")
    asks["get_transcript"] = {"since": stamp(began - 2)}
    one = rounds.add(case, place, ended, asks, thing)
    later.append((place, ended, {k: v for k, v in asks.items() if k != "get_transcript"}, None))
    rounds.wait(one, 45)
    time.sleep(dice.uniform(3, 5))


def stretch(rounds):
    import array
    middle, last = sentence(), sentence()
    order = dice.sample(TALK, 14)
    texts = order[:5] + [middle[0]] + order[5:] + [last[0]]
    whole, ends = array.array("h"), []
    for number, text in enumerate(texts):
        whole.extend(spoken(text, f"part{number}"))
        ends.append(len(whole) / 22050)
        whole.extend(array.array("h", bytes(2 * 1300)))
    began, box = time.time(), {}
    player = threading.Thread(target=lambda: box.update(times=play(whole, "stretch")))
    player.start()
    time.sleep(max(0, began + 0.3 + ends[5] - time.time()))
    middle[3]["get_transcript"] = {"since": stamp(began - 2)}
    rounds.add("c2-middle", middle[1], began + 0.3 + ends[5], middle[3], middle[2])
    player.join()
    last[3]["get_transcript"] = {"since": stamp(box["times"][1] - 40)}
    one = rounds.add("c2-last", last[1], box["times"][1], last[3], last[2])
    say("STRETCH seconds", round(len(whole) / 22050, 1), "middle sentence ends at", round(ends[5], 1))
    rounds.wait(one, 60)
    time.sleep(dice.uniform(3, 5))


def much_later(tools, rounds):
    same, other, young = collections.Counter(), collections.Counter(), 0
    for answer, start, asks, words in later:
        if time.time() - start < 300:
            young += 1
            continue
        for name, arguments in asks.items():
            hit = answer.lower() in tools.call(name, **arguments).lower()
            same[f"{name} {'found' if hit else 'missing'}"] += 1
        if words:
            for name in ("search", "ask"):
                hit = answer in tools.call(name, q=words)
                other[f"{name} {'found' if hit else 'missing'}"] += 1
    say("LATER same question", dict(same), "| other words", dict(other), "| under 5 minutes old, left out", young)


def table(rounds):
    groups = collections.defaultdict(list)
    for one in rounds.done + rounds.open:
        groups[one["case"]].append(one)
    for case, ones in sorted(groups.items()):
        limit = {"d": 20, "c1": 20, "c2-middle": 45, "c2-last": 45, "d-speech": 40}.get(case, 10)
        for name in ones[0]["asks"]:
            times = sorted(one["found"][name] for one in ones if name in one["found"])
            say("CASE", case, name, "rounds", len(ones), f"within {limit} s", sum(t <= limit for t in times), "found", len(times), "seconds", times)
        if ones[0]["about"]:
            say("CASE", case, "only the other words arrived", sum(not one["found"] and one["part"] is not None for one in ones))


def stuck():
    time.sleep(max(1, deadline + 15 - time.time()))
    say("STUCK, ended by the guard", int(time.time()))
    for one in (process, board and board.process):
        if one:
            one.kill()
    os._exit(6)


say(out(hands, "access"))
data.mkdir(mode=0o700)
build = out("/usr/sbin/sysctl", "-n", "kern.osversion")
for name, content in (("lock-check.json", {"build": build, "learnedAt": "2026-12-22T00:00:00Z"}), ("config.json", {"server": {"enabled": True, "port": 48761}}), ("control.json", {"paused": False, "callMode": plan != "first", "visualRecordEnabled": True}), ("onboarding.json", {"skipped": ["accessibility", "screenRecording", "microphone"]})):
    (data / name).write_text(json.dumps(content))
    (data / name).chmod(0o600)
process = subprocess.Popen([str(app / "Contents/MacOS/RecallApp")], env=env, stdin=subprocess.DEVNULL, stdout=open(work / "app.log", "w"), stderr=subprocess.STDOUT)
say("APP STARTED", int(time.time()))
board = rounds = None
threading.Thread(target=stuck, daemon=True).start()
code = 5
try:
    time.sleep(8)
    board = Board()
    board.neutral()
    for _ in range(3):
        if any(one.startswith("Screen text: recording") for one in lines()):
            break
        for title in ("Start recording", "Done"):
            say(" ", out(hands, "press", process.pid, title))
            time.sleep(3)
        board.neutral()
        time.sleep(6)
    for one in lines():
        say("  STATUS", one[:200])
    if process.poll() is not None or not any(one.startswith("Screen text: recording") for one in lines()):
        say("NOT RECORDING, app ended:", process.poll())
        say((work / "app.log").read_text()[-1200:])
        raise SystemExit(5)
    tools = None
    for _ in range(12):
        tools = Tools()
        first = tools.call("search", q="page")
        if "not recorded anything" not in first and not first.startswith("ERROR"):
            break
        tools.process.kill()
        time.sleep(5)
    say("TOOLS first answer", first[:160].replace("\n", " "))
    rounds = Rounds(tools)
    if plan == "first":
        for _ in range(3):
            page("a", board, rounds)
    else:
        for _ in range(5):
            for case, seconds in dice.sample([("a", None), ("b-1s", 1), ("b-2s", 2), ("b-4s", 4)], 4):
                page(case, board, rounds, seconds)
        for _ in range(4):
            talk("c1", rounds)
        for _ in range(3):
            if left() > 330:
                stretch(rounds)
        busy = [subprocess.Popen(["/usr/bin/yes"], stdout=subprocess.DEVNULL) for _ in range(4)]
        say("BUSY from", int(time.time()))
        try:
            time.sleep(5)
            for _ in range(4):
                if left() > 200:
                    page("d", board, rounds)
                    talk("d-speech", rounds)
        finally:
            for one in busy:
                one.kill()
        for _ in range(2):
            if left() > 110:
                grown(board, rounds)
        much_later(tools, rounds)
    while rounds.open and left() > 25:
        time.sleep(1)
    table(rounds)
    say("ERRORS", dict(rounds.errors))
    say("NOT IN FRONT", board.behind, "of", board.number)
    took = sorted(tools.took)
    say("ONE CALL seconds: middle", round(took[len(took) // 2], 3), "longest", round(took[-1], 3), "calls", len(took))
    for one in lines():
        say("  STATUS END", one[:200])
    code = 0
finally:
    if rounds:
        rounds.stop = True
        if code:
            say("ENDED EARLY, results so far:")
            table(rounds)
    say("QUIT ON PURPOSE", int(time.time()))
    out(tool, "quit", limit=20)
    time.sleep(3)
    if process.poll() is None:
        process.kill()
        say("KILLED ON PURPOSE", int(time.time()))
    if board:
        board.process.kill()
say("PROBE END", code)
os._exit(code)
