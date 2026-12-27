import array, copy, datetime, difflib, json, math, os, pathlib, plistlib, re, secrets, shutil, signal, subprocess, sys, threading, time, urllib.parse, urllib.request, wave

if os.environ.get("RECALL_CLOUD_JOB") != "1" or os.environ.get("GITHUB_ACTIONS") != "true" or os.environ.get("RUNNER_ENVIRONMENT") != "github-hosted":
    raise SystemExit("Only for GitHub's Macs.")
import serve

HERE = pathlib.Path(__file__).resolve().parent
work, STEP, GROUP, LABEL = pathlib.Path(sys.argv[1]).resolve(), sys.argv[2], sys.argv[3], sys.argv[4]
ID, PORT, DRIVER = os.environ.get("ANY_CALL_ID", "test.example.recall-any-call"), 48773, "BlackHole2ch_UID"
BUTTONS = ["Record It", "Take Notes"]
HANDS, voices, logs = work / "hands", work / "voices", work / "logs"
ROOM = "https://app.zoom.us/wc/90000000001/start"
MEET = "https://meet.google.com/abc-defg-hij"
SECOND = "https://app.zoom.us/wc/90000000002/start"
MEET_AGAIN = "https://meet.google.com/xyz-abcd-efg"
VIDEO, QUIET = "https://video.example/watch", "https://calendar.google.com/calendar/u/0/r/day"
OPENER = "Hello, can you hear me? I can hear you well. One more moment, we start very soon."
EXTRA = {
    "opener": ("Karen", OPENER, []),
    "long-opener": ("Karen", 'This is the first part of the recording. A brown horse stands beside the kitchen door. Seven apples lie on the wooden table. The teacher closes the window because the wind is cold. Somebody left a red umbrella near the stairs. The clock in the hall is ten minutes slow. A quiet dog sleeps under the piano. The gardener brings water for the roses. Two sisters read the newspaper on the balcony. The soup needs more salt and a little pepper.', []),
    "second": ("Daniel", "This other app talks about a giraffe in a hotel, an insect in the jungle, and a koala with a coin.", "giraffe hotel insect jungle koala coin".split()),
    "after": ("Daniel", "After the end somebody mentions an anchor, a diamond, a falcon, a cactus, and a lobster trap.", "anchor diamond falcon cactus lobster trap".split()),
    "dictation": ("Samantha", "Dear diary, today I planted seven tulips, fixed the wooden gate, and wrote a letter to my aunt. " * 2, []),
}
CALL = {"page": "call.html", "kind": "call", "title": "Made-up meeting", "leave": "Leave", "microphone": True, "connectsEarly": False, "openerFor": 35, "quietAtStart": 1, "pause": 0.8, "quietAtEnd": 1, "leavesByItself": False}
MEETING = {**CALL, "title": "Meet - abc-defg-hij", "leave": "Leave call"}
CHROME = f"{work.parent}/Google Chrome.app/Contents/MacOS/Google Chrome"
EDGE = "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge"

SCENES = {
    "meet-chrome": dict(kind="page", browser=CHROME, address=MEET, setup=MEETING, words="main", ask=True),
    "zoom-chrome": dict(kind="page", browser=CHROME, address=ROOM, setup={**CALL, "quietAtEnd": 5}, words="main", ask=True),
    "meet-edge": dict(kind="page", browser=EDGE, address=MEET, setup=MEETING, words="small-talk", ask=True),
    "meet-mute": dict(kind="page", browser=CHROME, address=MEET, setup=MEETING, words="main", ask=True, during={4: ["mute"], 7: ["unmute"]}),
    "meet-mute-lets-go": dict(kind="page", browser=CHROME, address=MEET, setup=MEETING, words="main", ask=True, during={4: ["release"], 9: ["open"]}),
    "zoom-joined-muted": dict(kind="page", browser=CHROME, address=ROOM, setup={**CALL, "startsMuted": True}, words="main", ask=True, during={3: ["open"]}, late=True),
    "meet-background-second-app": dict(kind="page", browser=CHROME, address=MEET, setup=MEETING, words="main", ask=True, during={3: ["tab"], 9: ["second"]}),
    "meet-video-goes-on": dict(kind="page", browser=CHROME, address=MEET, setup=MEETING, words="small-talk", ask=True, during={3: ["video"]}),
    "not-clicked": dict(kind="page", browser=CHROME, address=ROOM, setup={**CALL, "openerFor": 110}, words="small-talk", ask=True, clicks=False, waits=70),
    "late-click": dict(kind="page", browser=CHROME, address=MEET, setup={**MEETING, "openerFor": 110}, words="main", ask=True, waits=35),
    "busy-meet": dict(kind="page", browser=CHROME, address=MEET, setup=MEETING, words="main", ask=True, during={4: ["busy"]}),
    "busy-zoom": dict(kind="page", browser=CHROME, address=ROOM, setup=CALL, words="main", ask=True, during={4: ["busy"]}),
    "meet-not-clicked": dict(kind="page", browser=CHROME, address=MEET, setup={**MEETING, "openerFor": 60}, words="small-talk", ask=True, clicks=False, waits=30),
    "meet-again-not-clicked": dict(kind="page", browser=CHROME, address=MEET, setup=MEETING, words="small-talk", ask=True, again=MEET_AGAIN, then=dict(clicks=False, waits=20)),
    "meet-private-out": dict(kind="page", browser=CHROME, address=MEET, setup=MEETING, words="main", ask=True, during={2: ["private"]}),
    "every-word": dict(kind="page", browser=CHROME, address=MEET, setup={**MEETING, "opener": "long-opener", "openerPause": 0.1, "quietAtStart": 0, "pause": 0.3, "openerFor": 70}, words="every-word", ask=True, keeps=True),
    "every-word-again": dict(kind="page", browser=CHROME, address=ROOM, setup={**CALL, "opener": "long-opener", "openerPause": 0.1, "quietAtStart": 0, "pause": 0.3, "openerFor": 70}, words="every-word", ask=True, keeps=True, listens=True, muted=True),
    "two-in-a-row": dict(kind="page", browser=CHROME, address=ROOM, setup=CALL, words="small-talk", ask=True, again=SECOND),
    "app-call": dict(kind="app", words="main", ask=True),
    "app-joined-muted": dict(kind="app", words="main", ask=True, startsMuted=True, during={3: ["mic-on"]}, late=True),
    "app-quits": dict(kind="app", words="small-talk", ask=True, quits=True),
    "video": dict(kind="page", browser=CHROME, address=VIDEO, setup={**CALL, "page": "video.html", "microphone": False}, words="main", ask=False, lasts=80),
    "calendar-dictation": dict(kind="page", browser=CHROME, address=QUIET, setup={**CALL, "page": "calendar.html"}, words="main", ask=False, lasts=45),
    "zoom-lobby": dict(kind="page", browser=CHROME, address=ROOM, setup={**CALL, "kind": "lobby"}, words="main", ask=False, lasts=45),
    "podcast-app": dict(kind="steps", ask=False, steps=[(0, "A", "say main-00"), (12, "A", "say main-02"), (24, "A", "say main-05"), (36, "A", "say main-08"), (48, "A", "say main-10"), (60, "A", "hush")]),
    "dictation": dict(kind="steps", ask=False, steps=[(0, "A", "mic-on"), (2, "me", "dictation"), (32, "A", "mic-off")]),
    "dictation-with-beeps": dict(kind="steps", ask=False, steps=[(0, "A", "say beep"), (0.5, "A", "mic-on"), (2, "me", "dictation"), (14, "A", "say beep"), (26, "A", "say beep"), (32, "A", "mic-off"), (32.5, "A", "say beep")]),
    "voice-message": dict(kind="steps", ask=False, steps=[(0, "A", "record"), (1, "me", "dictation"), (15, "A", "record-end"), (17, "A", "listen-back"), (34, "A", "hush"), (36, "A", "record"), (37, "me", "dictation"), (50, "A", "record-end"), (51, "A", "listen-back"), (66, "A", "hush")]),
    "microphone-test": dict(kind="steps", ask=False, steps=[(0, "A", "hear-myself"), (1, "me", "dictation"), (4, "A", "hear-myself-end")]),
    "dictation-over-video": dict(kind="steps", ask=False, most=1, steps=[(0, "B", "say main-00"), (4, "A", "mic-on"), (5, "me", "dictation"), (12, "B", "say main-02"), (24, "B", "say main-05"), (36, "B", "say main-08"), (44, "A", "mic-off"), (48, "B", "hush")]),
}
GROUPS = {
    "try": ["meet-chrome"],
    "turn": ["meet-chrome"],
    "no-yes": ["meet-not-clicked", "meet-again-not-clicked"],
    "left-out": ["meet-private-out"],
    "stops": ["meet-chrome", "every-word"],
    "words": ["every-word", "every-word-again"],
    "published": ["every-word"],
    "published-meet": ["meet-chrome"],
    "first": ["meet-chrome", "zoom-chrome", "late-click", "not-clicked"],
    "busy": ["busy-meet", "busy-zoom"],
    "rest": ["app-call", "two-in-a-row", "video", "calendar-dictation"],
    "both": ["meet-chrome", "zoom-chrome", "not-clicked", "two-in-a-row", "video", "calendar-dictation"],
    "chrome": ["meet-chrome", "zoom-chrome", "meet-mute", "meet-mute-lets-go", "zoom-joined-muted", "meet-background-second-app", "meet-video-goes-on", "two-in-a-row"],
    "apps": ["meet-chrome", "app-call", "app-joined-muted", "app-quits", "meet-edge", "podcast-app", "dictation", "dictation-with-beeps", "voice-message", "microphone-test", "dictation-over-video"],
    "new": ["meet-chrome", "app-call", "zoom-chrome", "video", "calendar-dictation", "zoom-lobby", "dictation"],
}
SAME = {"fourteen": "14"}
held = []
MICROPHONE_QUESTION = re.compile(r"access (your|the) microphone", re.I)
EVIDENCE = pathlib.Path(os.environ["ANY_CALL_EVIDENCE"]) if os.environ.get("ANY_CALL_EVIDENCE") else None


def say(*parts):
    print(*parts, flush=True)


def out(*command, limit=60, **more):
    try:
        done = subprocess.run(list(map(str, command)), stdin=subprocess.DEVNULL, capture_output=True, text=True, errors="replace", timeout=limit, **more)
        return (done.stdout + done.stderr).strip()
    except subprocess.TimeoutExpired:
        return "TIMED OUT"


def start(*command, log=None, talk=False, **more):
    target = open(log, "w") if log else subprocess.DEVNULL
    child = subprocess.Popen(list(map(str, command)), stdin=subprocess.PIPE if talk else subprocess.DEVNULL, stdout=target, stderr=subprocess.STDOUT, text=True, **more)
    held.append(child)
    return child


class Opened:
    """A browser that macOS itself opened, as with a click in the Dock, so its sound belongs to it."""

    def __init__(self, browser, profile, arguments, log):
        bundle = browser.split("/Contents/")[0]
        said = out("/usr/bin/open", "-n", "-a", bundle, "--stdout", log, "--stderr", log, "--args", *arguments)
        shape, self.pid, until = f"^{re.escape(browser)} .*{re.escape(str(profile))}( |$)", None, time.time() + 25
        while not self.pid and time.time() < until:
            found = [int(one) for one in out("/usr/bin/pgrep", "-f", shape).split() if one.isdigit()]
            self.pid = min(found) if found else None
            time.sleep(0.3)
        if not self.pid:
            raise RuntimeError(f"the browser didn't open: {said[:120]}")

    def poll(self):
        try:
            os.kill(self.pid, 0)
        except ProcessLookupError:
            return 0
        return None

    def terminate(self):
        self.send(signal.SIGTERM)

    def kill(self):
        self.send(signal.SIGKILL)

    def send(self, order):
        try:
            os.kill(self.pid, order)
        except ProcessLookupError:
            pass

    def wait(self, longest):
        until = time.time() + longest
        while self.poll() is None:
            if time.time() > until:
                raise subprocess.TimeoutExpired("browser", longest)
            time.sleep(0.2)


def open_browser(browser, profile, arguments, address, log):
    opened = Opened(browser, profile, [*arguments, "--new-window", address], log)
    held.append(opened)
    return opened


def tell(child, *line):
    try:
        child.stdin.write(" ".join(map(str, line)) + "\n")
        child.stdin.flush()
    except (BrokenPipeError, ValueError):
        say("   NOT HEARD", *line)


def end(child):
    if child.poll() is None:
        child.terminate()
        try:
            child.wait(15)
        except subprocess.TimeoutExpired:
            child.kill()
            child.wait(10)


def make_voices(answers):
    voices.mkdir()
    lines = [(piece["id"], piece["voice"], piece["text"]) for pieces in answers["calls"].values() for piece in pieces]
    lines += [(name, voice, text) for name, (voice, text, _) in EXTRA.items()]
    for name, voice, text in lines:
        out("/usr/bin/say", "-v", voice, "-o", voices / f"{name}.aiff", text)
        out("/usr/bin/afconvert", "-f", "WAVE", "-d", "LEI16@48000", "-c", "1", voices / f"{name}.aiff", voices / f"{name}.wav")
        (voices / f"{name}.aiff").unlink(missing_ok=True)
    with wave.open(str(voices / "beep.wav"), "wb") as beep:
        beep.setparams((1, 2, 48000, 0, "NONE", ""))
        beep.writeframes(b"".join(int(6000 * (1 if (n // 55) % 2 else -1)).to_bytes(2, "little", signed=True) for n in range(12000)))
    say("VOICES", len(list(voices.glob("*.wav"))), "of", len(lines) + 1)


def seconds(name):
    with wave.open(str(voices / f"{name}.wav")) as sound:
        return round(sound.getnframes() / sound.getframerate(), 2)


def bundled(name):
    folder = work / "made" / f"{name}.app/Contents"
    if not folder.exists():
        (folder / "MacOS").mkdir(parents=True)
        shutil.copy(HANDS, folder / "MacOS" / name)
        (folder / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": f"test.example.{name.lower()}", "CFBundleName": name, "CFBundleExecutable": name, "CFBundlePackageType": "APPL", "NSMicrophoneUsageDescription": "A made-up app."}))
        out("/usr/bin/codesign", "-f", "-s", "-", folder.parent)
    return folder / "MacOS" / name


def app(name):
    heard = logs / f"{name}-{time.time():.0f}.txt"
    child = start(bundled(name), "app", log=heard, talk=True)
    child.heard = heard
    time.sleep(3)
    return child


def tidy(child):
    return " ; ".join(re.sub(r"^APP [0-9.]+ ", "", line) for line in child.heard.read_text().splitlines())[:900]


def devices():
    listed = out(HANDS, "devices")
    lines = [line for line in listed.splitlines() if line.startswith("DEVICE ")]
    ours = [line for line in lines if line.startswith(f"DEVICE {DRIVER} ")]
    return listed, bool(ours), any("| default input" in line for line in ours), any("| default output" in line for line in ours)


def driver_line(name):
    _, there, hears, plays = devices()
    say("DRIVER at the start of", name, "| there", there, "| is the microphone", hears, "| is the output", plays)
    return there and hears and not plays


def used(bundle, kind, since, until):
    rows = [line.split(" ", 2) for line in (logs / "users.txt").read_text().splitlines() if line.startswith("USERS ")]
    ends = [float(row[1]) for row in rows[1:]] + [time.time()]
    return round(sum(max(0, min(end, until) - max(float(row[1]), since)) for row, end in zip(rows, ends) if any(part.startswith(bundle) and f" {kind}1" in part for part in row[2].split(" | "))), 1)


def ask(path, data, **wanted):
    request = urllib.request.Request(f"http://127.0.0.1:{PORT}{path}?" + urllib.parse.urlencode(wanted), headers={"Authorization": "Bearer " + (data / "server-token").read_text().strip()})
    with urllib.request.urlopen(request, timeout=60) as reply:
        return json.loads(reply.read())


def when(text):
    return datetime.datetime.fromisoformat(text.replace("Z", "+00:00")).timestamp()


def stamp(moment):
    return datetime.datetime.fromtimestamp(moment, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def transcript(data, since, until):
    found, at = {}, since
    for _ in range(100):
        page = ask("/v1/transcript", data, since=stamp(at), until=stamp(until), limit=200)
        for one in page["entries"]:
            found[(when(one["startedAt"]), one.get("stream"), one["text"])] = True
        if not page.get("hasMore"):
            break
        at = max(at + 1, when(page["nextSince"]))
    return sorted(found, key=lambda one: one[0])


SERVICE = "test.example.recall-any-call"
clips_open = GROUP.startswith("published")


def keys_beforehand():
    """The two keys Recall would make itself, made here for Recall and its tool, in a keychain of the test's own. Otherwise macOS asks before the tool of a version built here may read them, and nobody answers. The keychain and its word never leave this Mac."""
    chain, word, tool_ = work / "test.keychain-db", secrets.token_hex(12), "/usr/bin/security"
    programs = [work / "app/Recall.app/Contents/MacOS" / name for name in ("RecallApp", "recall")]
    marks = [re.search(r"^CDHash=([0-9a-f]{40})", out("/usr/bin/codesign", "-dvvv", one), re.M)[1] for one in programs]
    for words in (["create-keychain", "-p", word, chain], ["set-keychain-settings", chain], ["unlock-keychain", "-p", word, chain]):
        out(tool_, *words)
    usual = re.findall(r'"([^"]+)"', out(tool_, "list-keychains", "-d", "user"))
    out(tool_, "list-keychains", "-d", "user", "-s", *usual, chain)
    who = [part for name in (*programs, "/usr/bin/security") for part in ("-T", name)]
    for account in ("database-key", "media-key"):
        out(tool_, "add-generic-password", "-s", SERVICE, "-a", account, "-X", secrets.token_hex(32), *who, chain)
        out(tool_, "set-generic-password-partition-list", "-S", "apple-tool:,apple:,unsigned:," + ",".join(f"cdhash:{one}" for one in marks), "-s", SERVICE, "-a", account, "-k", word, chain)


def tries_clips(recall):
    """Before the first call: whether the tool may open the test copy's history."""
    global clips_open
    said = tool(recall, "audio", "export", 1, "--out", work / "nothing.m4a", limit=20)
    clips_open = said != "TIMED OUT"
    if not clips_open:
        out("/usr/bin/pkill", "SecurityAgent")
    say("CLIPS", LABEL, "can be fetched" if clips_open else "can't be fetched, no answer within 20 s", "|", said[:120].replace(str(work), ""))


class Recall:
    def __init__(self, private):
        self.data, self.app = work / "data", work / "app/Recall.app"
        self.data.mkdir(mode=0o700)
        build = out("/usr/sbin/sysctl", "-n", "kern.osversion")
        for name, content in (
            ("lock-check.json", {"build": build, "learnedAt": "2026-12-22T00:00:00Z"}),
            ("config.json", {"recordPrivateWindows": private, "server": {"enabled": True, "port": PORT}}),
            ("control.json", {"paused": False, "callMode": False, "visualRecordEnabled": False}),
        ):
            (self.data / name).write_text(json.dumps(content))
            (self.data / name).chmod(0o600)
        for kind in os.environ.get("ANY_CALL_ASKS", "other").split():
            out("/usr/bin/defaults", "write", ID, f"meetingNotesPreference.{kind}", "ask")
        out("/usr/bin/defaults", "write", ID, "asksAboutAnyCall", "-bool", "false" if GROUP.startswith("published") or "other" not in os.environ.get("ANY_CALL_ASKS", "other").split() else "true")
        self.environment = dict(os.environ, RECALL_DATA_DIR=str(self.data), RECALL_MODELS_DIR=str(work / "models"), RECALL_KEYCHAIN_SERVICE=SERVICE)
        if not GROUP.startswith("published"):
            try:
                keys_beforehand()
            except Exception as error:
                say("KEYS NOT MADE BEFOREHAND", type(error).__name__, str(error)[:200])
        self.began = time.time()
        self.process = start(self.app / "Contents/MacOS/RecallApp", log=logs / "recall.txt", env=self.environment)
        time.sleep(10)
        for title in ("Start recording", "Done"):
            say("  ", out(HANDS, "press", self.process.pid, title))
            time.sleep(3)
        for _ in range(60):
            if self.status().get("state") == "recording" and any("mic recording" in line for line in self.sound()):
                break
            time.sleep(1)
        self.cards = logs / "cards.txt"
        start(HANDS, "cards", self.process.pid, *BUTTONS, log=self.cards)
        say("RECALL", LABEL, self.status().get("state"), str(self.status().get("message"))[:160], "| private windows", private, "|", self.sound())
        if self.status().get("state") != "recording" or not any("mic recording" in line for line in self.sound()):
            raise SystemExit("STOPPED_RECALL_IS_NOT_RECORDING")
        if not GROUP.startswith("published"):
            tries_clips(self)

    def status(self):
        try:
            return json.loads((self.data / "app-status.json").read_text())
        except (OSError, ValueError):
            return {}

    def sound(self):
        return [line.replace("\n", " ") for line in self.status().get("sources") or [] if line.startswith("Audio")]

    def hears_others(self):
        return any("system recording" in line for line in self.sound())

    def shown(self, since):
        found, is_open = [], False
        for line in self.cards.read_text().splitlines():
            parts = line.split(" ", 2)
            if parts[0] == "CARD":
                if not is_open and float(parts[1]) >= since:
                    found.append((float(parts[1]), parts[2]))
                is_open = True
            elif parts[0] == "GONE":
                is_open = False
        return found

    def whole_log(self):
        minutes = int((time.time() - self.began) / 60) + 2
        return out("/usr/bin/log", "show", "--info", "--last", f"{minutes}m", "--style", "compact", "--predicate", f'processID == {self.process.pid} AND subsystem == "io.github.harsha0912.recall"', limit=180)

    def stayed(self, since, until):
        """How long each question stayed on the screen."""
        spans, opened = [], None
        for line in self.cards.read_text().splitlines():
            parts = line.split(" ", 2)
            if parts[0] == "CARD" and opened is None:
                opened = float(parts[1])
            elif parts[0] == "GONE" and opened is not None:
                if since <= opened <= until:
                    spans.append(round(float(parts[1]) - opened, 1))
                opened = None
        return spans + (["still open"] if opened is not None and since <= opened <= until else [])

    def log(self):
        for line in self.whole_log().splitlines():
            found = re.search(r"(call sound |call app: |call looked |call check |screen permission took |system audio |meeting |the list of apps |chunk |speech check |mic uses |a privacy check |the privacy check ).*", line)
            if found:
                try:
                    yield datetime.datetime.strptime(line[:23], "%Y-%m-%d %H:%M:%S.%f").timestamp(), found[0][:700]
                except ValueError:
                    pass


class Scene:
    def __init__(self, name, recall, pages, arguments, answers, voice):
        self.name, self.plan, self.recall, self.pages, self.arguments, self.voice = name, SCENES[name], recall, pages, arguments, voice
        self.profile, self.first = name, None
        self.pieces = answers["calls"].get(self.plan.get("words"), [])
        self.said, self.marks, self.mine, self.kept, self.playing = {}, {}, [], None, []

    def listen(self):
        """The whole Mac's sound beside the call, so silence can be told apart from sound Recall lost."""
        self.kept = (work / f"{self.name}.raw", logs / f"{self.name}-keep.txt")
        self.mine.append(start(HANDS, "keep", self.kept[0], log=self.kept[1]))

    def me(self, name):
        if self.voice:
            tell(self.voice, voices / f"{name}.wav")
        self.said[name] = time.time()

    def browser(self, address, first=False, more=()):
        profile = work / "profiles" / self.profile
        options = [*self.arguments(profile), *more]
        if not first:
            return start(self.plan["browser"], *options, address, log=logs / f"{self.name}-more.txt")
        log = logs / f"{self.name}-browser.txt"
        if (work / "way").read_text() == "macos":
            child = open_browser(self.plan["browser"], profile, options, address, log)
        else:
            child = start(self.plan["browser"], *options, "--new-window", address, log=log)
        self.mine.append(child)
        return child

    def order(self, order):
        self.marks[order] = time.time()
        if order == "busy":
            burning = [start("/usr/bin/yes") for _ in range(os.cpu_count() or 3)]
            self.mine += burning
            threading.Timer(20, lambda: [one.kill() for one in burning if one.poll() is None]).start()
            say("   BUSY", self.name, "for 20 s from now,", len(burning), "programs that only calculate")
        elif order == "tab":
            self.pages_quietly(QUIET, {**CALL, "page": "calendar.html", "microphone": False})
        elif order == "video":
            self.pages_quietly(VIDEO, {**CALL, "page": "video.html", "microphone": False, "pieces": [{"id": "second", "side": "others", "seconds": seconds("second")}]})
        elif order == "private":
            self.pages_quietly(VIDEO, {**CALL, "page": "video.html", "microphone": False, "pieces": [{"id": "second", "side": "others", "seconds": seconds("second")}]}, "--incognito")
            until = time.time() + 15
            while time.time() < until and not self.pages.seen("say", id="second"):
                time.sleep(0.1)
            if heard := self.pages.seen("say", id="second"):
                self.said["second"] = heard[0]["at"]
            say("   PRIVATE WINDOW", self.name, "speaks" if heard else "NEVER SPOKE")
        elif order == "second":
            other = app("Second")
            self.mine.append(other)
            tell(other, "say", voices / "second.wav")
            self.said["second"] = time.time()
        elif self.plan["kind"] == "app":
            tell(self.call, order)
        else:
            self.pages.order(order)

    def pages_quietly(self, address, setup, *more):
        parts = urllib.parse.urlsplit(address)
        with self.pages.lock:
            self.pages.pages[(parts.hostname, parts.path)] = setup
        self.browser(address, more=more)

    def wait_for_card(self, since, longest):
        while time.time() < since + longest:
            if cards := self.recall.shown(since):
                return cards[0]
            time.sleep(0.25)
        return None

    def press(self, card, since, words):
        pressed = out(HANDS, "press", self.recall.process.pid, *BUTTONS)
        if pressed.startswith("PRESSED") and pressed.endswith(" 0"):
            self.marks["pressed"] = time.time()
        self.marks["asked after"] = round(card[0] - since, 1)
        say("   ASKED", self.name, self.marks["asked after"], words, "|", card[1][:700], "|", pressed)
        time.sleep(4)
        rows = [line.split(" ", 2) for line in self.look.read_text().splitlines()]
        say("   WINDOWS", self.name, "around the click:", [f"{float(row[0]) - self.marks.get('pressed', card[0]):.1f} s {row[1]} {row[2]}" for row in rows if card[0] - 3 <= float(row[0]) <= card[0] + 12][:14])

    def answer(self, since, longest):
        card = self.wait_for_card(since, longest)
        if card and not self.plan.get("clicks", True):
            self.marks["asked after"] = round(card[0] - since, 1)
            say("   ASKED", self.name, self.marks["asked after"], "s after sound and microphone, nobody clicks |", card[1][:700])
            time.sleep(self.plan.get("waits", 0))
        elif card:
            time.sleep(max(0, card[0] + self.plan.get("waits", 0) - time.time()))
            self.press(card, since, "s after sound and microphone")
        else:
            say("   NOT ASKED", self.name, "in", longest, "s")
        return card

    def page_call(self, address):
        setup = {**self.plan["setup"], "pieces": [{"id": one["id"], "side": one["side"], "seconds": seconds(one["id"])} for one in self.pieces]}
        if self.plan.get("listens") or (work / "microphone").read_text() == "none":
            setup["microphone"] = False
        self.pages.show(address, setup)
        if self.plan.get("muted"):
            say("   MUTED", self.name, out("/usr/bin/osascript", "-e", "set volume with output muted", "-e", "get volume settings"))
        self.look = logs / f"{self.name}-windows.txt"
        self.mine.append(start(work / "look", self.look.with_suffix(".stop"), 900, log=self.look))
        self.listen()
        self.browser(address, first=True)
        began, opener = time.time(), setup.get("opener", "opener")
        while time.time() < began + 40 and not self.pages.seen("say", id=opener):
            time.sleep(0.2)
        opened = self.pages.seen("say", id=opener)
        microphone = [one.get("label") for one in self.pages.seen("microphone")] or [one.get("error") for one in self.pages.seen("microphone failed")]
        say("   PAGE", self.name, "microphone", microphone or "not opened", "| connection", [one.get("state") for one in self.pages.seen("connection")], "| others", [one["event"] for one in self.pages.events if one["event"].startswith("others")])
        if not opened:
            say("   CONTROL FAILED", self.name, "the page never played", [one for one in self.pages.events][-4:])
            return None
        joined = opened[0]["at"]
        card = None if self.plan.get("late") else self.answer(joined, 30)
        time.sleep(3)
        self.pages.order("go")
        done, late = set(), None
        while not self.pages.seen("all said") and time.time() < joined + 240:
            for turn, piece in enumerate(self.pieces):
                if piece["id"] in done or not (self.pages.seen("say", id=piece["id"]) or self.pages.seen("silence", id=piece["id"])):
                    continue
                done.add(piece["id"])
                if piece["side"] == "you":
                    self.me(piece["id"])
                else:
                    self.said[piece["id"]] = time.time()
                for order in self.plan.get("during", {}).get(turn, []):
                    self.order(order)
                    late = time.time() if order == "open" and self.plan.get("late") else late
            if self.plan.get("late") and not card:
                if cards := self.recall.shown(joined):
                    card = cards[0]
                    self.press(card, late or joined, "s after unmuting" if late else "s after joining muted")
            time.sleep(0.1)
        if self.plan.get("late") and not card:
            say("   NOT ASKED", self.name, "until the end")
        self.marks["sound before leaving"] = self.recall.hears_others()
        say("   ARRIVED", self.name, "voices in the page, energy so far:", [round(one.get("energy") or 0, 3) for one in self.pages.seen("arrived")][-1:], "| Recall says", self.recall.sound())
        self.pages.order("leave")
        time.sleep(2)
        if self.plan.get("muted"):
            say("   STILL MUTED", self.name, out("/usr/bin/osascript", "-e", "get volume settings"))
            out("/usr/bin/osascript", "-e", "set volume without output muted")
        self.marks["left"] = (self.pages.seen("hung up") or [{"at": time.time()}])[0]["at"]
        self.playing = self.pages.seen("playing")
        keep_file(f"{self.name}-page.json", json.dumps(self.pages.events, indent=1))
        return joined

    def app_call(self):
        self.listen()
        self.call = app("Talker")
        self.mine.append(self.call)
        if not self.plan.get("startsMuted"):
            tell(self.call, "mic-on")
        joined, card, late = time.time(), None, None
        while time.time() < joined + 33 and not card:
            tell(self.call, "say", voices / "opener.wav")
            card = self.wait_for_card(joined, time.time() - joined + seconds("opener") + 0.5)
            if self.plan.get("late"):
                break
        if card:
            self.press(card, joined, "s after sound and microphone")
        elif not self.plan.get("late"):
            say("   NOT ASKED", self.name, "in 33 s")
        time.sleep(3)
        for turn, piece in enumerate(self.pieces):
            if piece["side"] == "you":
                self.me(piece["id"])
            else:
                tell(self.call, "say", voices / f"{piece['id']}.wav")
                self.said[piece["id"]] = time.time()
            for order in self.plan.get("during", {}).get(turn, []):
                self.order(order)
                late = time.time() if order == "mic-on" else late
            until = time.time() + seconds(piece["id"]) + 0.8
            while time.time() < until:
                if self.plan.get("late") and not card and (cards := self.recall.shown(joined)):
                    card = cards[0]
                    self.press(card, late or joined, "s after unmuting" if late else "s after joining muted")
                time.sleep(0.1)
        if self.plan.get("late") and not card:
            say("   NOT ASKED", self.name, "until the end")
        self.marks["sound before leaving"] = self.recall.hears_others()
        tell(self.call, "quit" if self.plan.get("quits") else "leave")
        self.marks["left"] = time.time()
        time.sleep(1)
        say("   APP", self.name, tidy(self.call))
        return joined

    def steps(self):
        apps = {name: app({"A": "Speaker", "B": "Player"}[name]) for name in sorted({who for _, who, _ in self.plan["steps"] if who != "me"})}
        self.mine += apps.values()
        began = time.time()
        for at, who, line in self.plan["steps"]:
            time.sleep(max(0, began + at - time.time()))
            if who == "me":
                self.me(line)
            else:
                order, _, name = line.partition(" ")
                tell(apps[who], order, *([voices / f"{name}.wav"] if name else []))
        time.sleep(8)
        for name, made in apps.items():
            say("   APP", self.name, name, tidy(made))
        return began

    def run(self):
        kind, began = self.plan["kind"], time.time()
        if not self.plan["ask"] and kind == "page":
            setup = {**self.plan["setup"], "pieces": [{"id": one["id"], "side": one["side"], "seconds": seconds(one["id"])} for one in self.pieces]}
            self.pages.show(self.plan["address"], setup)
            self.browser(self.plan["address"], first=True)
            if setup["microphone"]:
                time.sleep(8)
                self.me("dictation")
            time.sleep(max(0, began + self.plan["lasts"] - time.time()))
            say("   PAGE", self.name, sorted({one["event"] for one in self.pages.events}))
        elif kind == "steps":
            began = self.steps()
        else:
            began = self.app_call() if kind == "app" else self.page_call(self.plan["address"])
            if began is None:
                self.close()
                return None
            if self.plan.get("again"):
                time.sleep(12)
                self.first, self.first_began = copy.copy(self), began
                self.first.said, self.first.marks, self.first.ended = dict(self.said), dict(self.marks), time.time()
                self.said, self.marks, self.name = {}, {}, self.name + "-second"
                self.plan = {**self.plan, **self.plan.get("then", {})}
                began = self.page_call(self.plan["again"])
                if began is None:
                    self.close()
                    return None
            for _ in range(40):
                if not self.recall.hears_others():
                    break
                time.sleep(0.5)
            stopped = time.time() - self.marks["left"]
            self.marks["others off after"] = round(stopped, 1) if not self.recall.hears_others() else "still on"
            other = app("Later")
            self.mine.append(other)
            tell(other, "say", voices / "after.wav")
            self.said["after"] = time.time()
            time.sleep(seconds("after") + 3)
        self.ended = time.time()
        self.close()
        return began

    def close(self):
        for child in self.mine:
            end(child)
        self.mine = []
        time.sleep(6)


def kept(found, keys, stream, at, length):
    near = " ".join(text for start, side, text in found if side == stream and at - 25 <= start <= at + length + 5).lower()
    return [key for key in keys if re.search(rf"\b({re.escape(key)}|{SAME.get(key, key)})", near)]


def score(scene, began, recall, logged):
    name, plan, marks = scene.name, scene.plan, scene.marks
    cards = [card for card in recall.shown(began - 1) if card[0] <= scene.ended + (0 if name == "two-in-a-row" else 5)]
    bundle = {CHROME: "com.google.Chrome", EDGE: "com.microsoft.edgemac"}.get(plan.get("browser"), "test.example.talker" if plan["kind"] == "app" else "test.example.speaker")
    mic, sound = used(bundle, "in", began - 5, scene.ended), used(bundle, "out", began - 5, scene.ended)
    silent = (not mic and name not in ("video", "podcast-app")) or (not sound and name not in ("dictation", "calendar-dictation", "zoom-lobby", "dictation-over-video"))
    most = 1 if plan["ask"] else plan.get("most", 0)
    right = len(cards) == 1 and marks.get("asked after", 99) <= 20 if plan["ask"] else len(cards) <= most
    say("SCENE", LABEL, name, "| should ask", plan["ask"], "| asked", len(cards), "times at", [round(card[0] - began, 1) for card in cards], "| microphone on", mic, "s | sound on", sound, "s |", "CONTROL FAILED, microphone or sound never opened" if silent else "asking GOOD" if right else "asking NOT GOOD")
    say("   QUESTION", LABEL, name, "stayed", recall.stayed(began - 1, scene.ended + 5), "s | clicked", round(marks["pressed"] - marks.get("asked after", 0) - began, 1) if "pressed" in marks else "not", "s after it came")
    if plan["ask"]:
        found = [one for one in transcript(recall.data, began - 10, scene.ended + 20) if one[0] <= scene.ended]
        counts_from = marks["pressed"] + 2.5 if "pressed" in marks else 0
        clicked = marks.get("pressed", scene.ended + 20)
        early = sum(len(text.split()) for start, side, text in found if side == "system" and start < clicked - 1)
        say("PART", LABEL, name, "| words of the others from before the click" if "pressed" in marks else "| words of the others, nobody clicked", early, "GOOD" if early == 0 else "NOT GOOD")
        for side, stream in (("others", "system"), ("you", "mic")):
            if side == "others" and not plan.get("clicks", True) or side == "you" and plan.get("keeps"):
                continue
            pieces = [piece for piece in scene.pieces if piece["side"] == side and scene.said.get(piece["id"], -1) >= counts_from]
            row = [(len(kept(found, piece["keys"], stream, scene.said[piece["id"]], seconds(piece["id"]))), len(piece["keys"])) for piece in pieces]
            have, wanted = sum(a for a, _ in row), sum(b for _, b in row)
            say("PART", LABEL, name, side, "| key words", have, "of", wanted, "NOTHING PROVEN, my side is silent" if side == "you" and not scene.voice else "GOOD" if wanted and have >= 0.95 * wanted else "NOT GOOD", "| by sentence", " ".join(f"{a}/{b}" for a, b in row), "| first whole", bool(row) and row[0][0] == row[0][1], "| last whole", bool(row) and row[-1][0] == row[-1][1])
        for side in sorted({one[1] or "none" for one in found}):
            texts = [f"{start - began:.0f}: {text}" for start, stream, text in found if (stream or "none") == side]
            say("   WRITTEN", LABEL, name, "stream", side, "|", len(texts), "entries |", " / ".join(texts)[:1500])
        if not found:
            say("   WRITTEN", LABEL, name, "nothing at all")
        crossed = sum(len(kept(found, piece["keys"], "mic", scene.said[piece["id"]], seconds(piece["id"]))) for piece in scene.pieces if piece["side"] == "others" and piece["id"] in scene.said)
        strange = {key: len(kept(found, EXTRA[key][2], "system", scene.said[key], seconds(key))) for key in ("second", "after") if key in scene.said}
        left = marks.get("left", scene.ended)
        later = sum(len(text.split()) for start, side, text in found if side == "system" and left + 10 < start <= scene.ended)
        ends = [round(at - left, 1) for at, text in logged if text.startswith("call sound ended") and began <= at <= scene.ended + 5]
        say("PART", LABEL, name, "| others' words on my side", crossed, "| words of other apps in the call's sound", strange, "| words in the call's sound from 10 s after leaving", later, "| log: call sound ended, seconds from leaving", ends, "| status off after", marks.get("others off after"), "| on before leaving", marks.get("sound before leaving"), "| pressed", "pressed" in marks)
    lines = [one for one in logged if began - 3 <= one[0] <= scene.ended + 5 and not one[1].endswith("none dropped")]
    always = re.compile(r"call sound |system audio hold|a privacy check |the privacy check ")
    for turn, (at, text) in enumerate(lines):
        if turn < 80 or always.match(text):
            say("   LOG", LABEL, name, round(at - began, 1), text)
    busy = [(at, one, top) for at, one, top in load() if began <= at <= scene.ended]
    if busy:
        levels = sorted(one for _, one, _ in busy)
        say("   LOAD", LABEL, name, "| processor busy, middle", levels[len(levels) // 2], "% most", levels[-1], "% | measured", len(levels), "times, over 90 %", sum(one > 90 for one in levels), "| busiest moments", [(round(at - began), one, top) for at, one, top in sorted(busy, key=lambda one: -one[1])[:3]])


def plain(text):
    return re.findall(r"[a-z0-9']+", text.lower().replace("\u2019", "'"))


def sound_was_whole(scene, recall):
    """Whether the whole Mac's own recording holds the others' key words, for the calls without a word by word check."""
    name, marks = scene.name, scene.marks
    first = re.search(r"KEEP ([0-9.]+)", scene.kept[1].read_text())
    pieces = [piece for piece in scene.pieces if piece["side"] == "others" and piece["id"] in scene.said]
    if not first or not pieces or "left" not in marks:
        return
    raw, wanted, have = scene.kept[0].read_bytes(), 0, 0
    begin = max(0, min(scene.said[piece["id"]] for piece in pieces) - 1 - float(first[1]))
    sound, words = raw[2 * round(begin * 16000):2 * round((marks["left"] - float(first[1])) * 16000)], []
    for at in range(0, len(sound), 32000 * 15):
        words += read(recall, sound[at:at + 32000 * 17])
    for piece in pieces:
        wanted += len(piece["keys"])
        have += sum(any(re.fullmatch(rf"({re.escape(key)}|{SAME.get(key, key)}).*", word) for word in words) for key in piece["keys"])
    say("PART", LABEL, name, "| the whole Mac's own recording has", have, "of", wanted, "of the others' key words", *(["and of the private window's", sum(any(word.startswith(key) for word in words) for key in EXTRA["second"][2]), "of", len(EXTRA["second"][2])] if "second" in scene.said else []), "SOUND WAS WHOLE" if have >= 0.95 * wanted else "SOUND WAS ALREADY BROKEN, the others' words are NOT MEASURED")


def second_by_second(scene, recall):
    """Whether the page was still playing in each second in which the whole Mac's recording was silent or got nothing."""
    name, marks = scene.name, scene.marks
    heard = {int(at): (int(samples), float(peak)) for at, samples, peak in re.findall(r"SECOND (\d+) samples (\d+) peak ([0-9.]+)", scene.kept[1].read_text())}
    page = scene.playing
    if not heard or len(page) < 2 or "left" not in marks:
        say("SECONDS", LABEL, name, "NOT MEASURED | recorder", len(heard), "| page", len(page))
        return
    rows = []
    for at in range(int(page[0]["at"]) + 1, int(marks["left"])):
        samples, peak = heard.get(at, (0, 0.0))
        before, after = [one for one in page if one["at"] <= at][-1:], [one for one in page if one["at"] >= at + 1][:1]
        moved = {key: round(after[0][key] - before[0][key], 4) for key in ("time", "energy", "played") if before and after and before[0].get(key) is not None and after[0].get(key) is not None}
        rows.append((at, samples, peak, moved, after[0].get("paused") if after else None))
    say("SECONDS", LABEL, name, len(rows), "| recorder got under half the sound", sum(row[1] < 8000 for row in rows), "| silent", sum(row[2] < 0.003 for row in rows), "| page's clock stood still", sum(row[3].get("time") == 0 for row in rows), "| page got no voice", sum(row[3].get("energy") == 0 for row in rows), "| page's lines", len(page))
    found, quiet = [one for one in transcript(recall.data, marks.get("pressed", 0) - 2, marks["left"] + 2) if one[1] == "system"], []
    for row in rows + [None]:
        if row and (row[2] < 0.003 or row[1] < 8000):
            quiet.append(row)
            continue
        if len(quiet) >= 2:
            first, last = quiet[0][0], quiet[-1][0] + 1
            say("   QUIET", LABEL, name, "for", last - first, "s from", round(first - marks.get("pressed", first), 1), "s after the click | samples", [one[1] for one in quiet][:20], "| the page moved on by", [one[3] for one in quiet][:20], "| paused", sorted({str(one[4]) for one in quiet}), "| Recall's entries that begin then", sum(first <= one[0] < last for one in found))
        quiet = []


def every_word(scene, recall):
    """What Recall wrote beside what the same model writes from the whole Mac's sound of the same time."""
    name, marks = scene.name, scene.marks
    said = " ".join([EXTRA["long-opener"][1]] + [piece["text"] for piece in scene.pieces])
    found = [one for one in transcript(recall.data, marks.get("pressed", 0) - 2, marks.get("left", 0) + 2) if one[1] == "system"]
    first = re.search(r"KEEP ([0-9.]+)", scene.kept[1].read_text())
    if not found or not first or "pressed" not in marks:
        say("WORDS", LABEL, name, "NOT MEASURED | Recall's entries", len(found), "| the whole Mac", first and first[0], "| pressed", "pressed" in marks)
        return
    raw, begins = scene.kept[0].read_bytes(), found[0][0]
    cut = raw[2 * round(max(0, marks["pressed"] - float(first[1])) * 16000):2 * round((marks["left"] - float(first[1])) * 16000)]
    file = work / f"{name}-whole.wav"
    with wave.open(str(file), "wb") as sound:
        sound.setparams((1, 2, 16000, 0, "NONE", ""))
        sound.writeframes(cut)
    written = out(work / "app/Recall.app/Contents/MacOS/recall", "transcribe", file, "--chunk-seconds", "30", "--no-speakers", "--json", limit=400, env=dict(recall.environment, RECALL_DATA_DIR=str(work / "other-data"), RECALL_KEYCHAIN_SERVICE=ID + ".words"))
    say("   JSON", LABEL, name, written[:600].replace("\n", " "))
    texts = re.findall(r'"text"\s*:\s*"((?:[^"\\]|\\.)*)"', written)
    ours, whole, truth = plain(" ".join(one[2] for one in found)), plain(" ".join(json.loads(f'"{text}"') for text in texts)), plain(said)
    right = sum(block.size for block in difflib.SequenceMatcher(None, truth, whole, autojunk=False).get_matching_blocks())
    if right < 0.85 * len(whole) or len(whole) < 200:
        say("WORDS", LABEL, name, "NOT MEASURED, the whole Mac's own sound was already broken or missing | of its", len(whole), "words", right, "were said")
        say("   WHOLE MAC", LABEL, name, " ".join(whole)[:3000])
        say("   RECALL", LABEL, name, " ".join(ours)[:3000])
        return
    say("WORDS", LABEL, name, "| Recall's first sound", round(begins - marks["pressed"], 2), "s after the click | seconds from there to the end", round(marks["left"] - begins, 1), "| words Recall", len(ours), "| whole Mac", len(whole), "| said in all", len(truth))
    say("WORDS", LABEL, name, "| Recall begins with:", " ".join(ours[:8]), "| whole Mac from the click on:", " ".join(whole[:16]))
    known, count, lead = set(truth), 0, 0
    for kind, a, b, c, d in difflib.SequenceMatcher(None, whole, ours, autojunk=False).get_opcodes():
        if kind == "equal":
            continue
        if a == 0 and c == d == 0:
            lead = b
            say("WORDS", LABEL, name, "| from the click to Recall's first word", b, "words:", " ".join(whole[a:b]))
            continue
        count += 1
        place = "START" if a < lead + 6 else "END" if a >= len(whole) - 4 else "MIDDLE"
        say("   DIFFERENT", LABEL, name, place, "| whole Mac:", " ".join(whole[a:b]) or "nothing", "| Recall:", " ".join(ours[c:d]) or "nothing", "| after:", " ".join(whole[max(0, a - 4):a]), "| the whole Mac's words were said:", all(word in known for word in whole[a:b]))
    say("WORDS", LABEL, name, "| places that differ", count, "| ALL WORDS THE SAME" if count == 0 else "| READ THEM ABOVE")
    say("   WHOLE MAC", LABEL, name, " ".join(whole)[:3000])
    say("   RECALL", LABEL, name, " ".join(ours)[:3000])


OLD = work / "published/Recall.app/Contents/MacOS/recall"


def tool(recall, *words, other=False, old=False, limit=300):
    name = "old" if old else "other"
    more = dict(RECALL_DATA_DIR=str(work / f"{name}-data"), RECALL_KEYCHAIN_SERVICE=f"test.example.recall-any-call.{name}") if other else {}
    return out(OLD if old else work / "app/Recall.app/Contents/MacOS/recall", *words, limit=limit, env=dict(recall.environment, **more))


def samples(file):
    """The sound in a WAV file. Python's own reader refuses the longer header that macOS writes for saved clips."""
    content, at = file.read_bytes(), 12
    if content[:4] != b"RIFF" or content[8:12] != b"WAVE":
        raise ValueError("not a WAV file")
    shape = None
    while at + 8 <= len(content):
        name, length = content[at:at + 4], int.from_bytes(content[at + 4:at + 8], "little")
        if name == b"fmt ":
            shape = int.from_bytes(content[at + 10:at + 12], "little"), int.from_bytes(content[at + 12:at + 16], "little"), int.from_bytes(content[at + 22:at + 24], "little")
        if name == b"data":
            if shape != (1, 16000, 16):
                raise ValueError(f"another kind of sound {shape}")
            return content[at + 8:at + 8 + length]
        at += 8 + length + length % 2
    raise ValueError("no sound in the file")


def decibels(sound):
    values = array.array("h", sound)
    return round(20 * math.log10(max(1e-6, math.sqrt(sum(one * one for one in values) / max(1, len(values))) / 32768)), 1)


def quietest_stretch(sound, start, end):
    """The longest stretch below -55 dB between two moments of a clip, in steps of 0.03 s as the app's own cutter counts."""
    longest = (0, 0.0, None)
    first = None
    for at in range(int(start / 0.03), int(end / 0.03) + 1):
        part = sound[at * 960:at * 960 + 960]
        quiet = len(part) == 960 and decibels(part) <= -55
        if quiet and first is None:
            first = at
        if not quiet and first is not None:
            longest = max(longest, (at - first, round(first * 0.03, 2), decibels(sound[first * 960:at * 960])), key=lambda one: one[0])
            first = None
    return f"{longest[0] * 0.03:.2f} s from {longest[1]} at {longest[2]} dB" if longest[0] else "none"


def read(recall, sound, old=False):
    file = work / "one-piece.wav"
    with wave.open(str(file), "wb") as piece:
        piece.setparams((1, 2, 16000, 0, "NONE", ""))
        piece.writeframes(sound)
    written = tool(recall, "transcribe", file, "--no-speakers", "--json", other=True, old=old)
    return plain(" ".join(json.loads(f'"{text}"') for text in re.findall(r'"text"\s*:\s*"((?:[^"\\]|\\.)*)"', written)))


def loudness(sound):
    values = array.array("h", sound)
    return [math.sqrt(sum(one * one for one in values[n:n + 800]) / 800) for n in range(0, len(values) - 799, 800)]


def shift(clip, whole):
    """How many steps of 0.05 s the clip starts after the beginning of the whole Mac's piece, by its loudness."""
    best = (0, None)
    for lag in range(0, len(whole) - len(clip) + 1):
        part = whole[lag:lag + len(clip)]
        a, b = sum(clip) / len(clip), sum(part) / len(part)
        top = sum((x - a) * (y - b) for x, y in zip(clip, part))
        low = math.sqrt(sum((x - a) ** 2 for x in clip) * sum((y - b) ** 2 for y in part)) or 1
        best = max(best, (top / low, lag), key=lambda one: one[0])
    return best


def lacks(more, less):
    return [" ".join(more[a:b]) for kind, a, b, c, d in difflib.SequenceMatcher(None, more, less, autojunk=False).get_opcodes() if kind != "equal" and (b - a) - (d - c) >= 2]


def every_clip(scene, recall):
    """Each clip Recall saved: its sound beside the whole Mac's, and its text read again."""
    name, marks = scene.name, scene.marks
    raw, first = scene.kept[0].read_bytes(), float(re.search(r"KEEP ([0-9.]+)", scene.kept[1].read_text())[1])
    entries = [one for one in transcript(recall.data, marks["pressed"] - 2, marks["left"] + 2) if one[1] == "system"]
    clips, missing, folder = [], 0, work / f"{name}-clips"
    folder.mkdir()
    for number in range(1, 400):
        file = folder / f"{number}.m4a"
        said = tool(recall, "audio", "export", number, "--out", file, limit=30)
        if said == "TIMED OUT":
            say("CLIPS", LABEL, name, "NOT LOOKED UP, no answer within 30 s at number", number)
            break
        found = re.search(r"id \d+  (\w+)  ([0-9.]+) s  .*?  (\d{4}-\S+Z)", said)
        if not found:
            missing += 1
            if number == 1:
                say("CLIPS", LABEL, name, "first answer:", said[:300])
            if missing > 12:
                break
            continue
        missing = 0
        start, length = when(found[3]), float(found[2])
        if found[1] == "system" and marks["pressed"] - 3 <= start <= marks["left"] + 2:
            out("/usr/bin/afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", file, file.with_suffix(".wav"))
            clips.append((start, length, file.with_suffix(".wav")))
    say("CLIPS", LABEL, name, len(clips), "of the call | seconds in all", round(sum(one[1] for one in clips), 1), "| the call", round(marks["left"] - marks["pressed"], 1))
    before = None
    for turn, (start, length, file) in enumerate(sorted(clips)):
        sound = samples(file)
        begin = max(0, start - 1.5 - first)
        beside = raw[2 * round(begin * 16000):2 * round((begin + len(sound) / 32000 + 4) * 16000)]
        mine, theirs = loudness(sound), loudness(beside)
        like, lag = shift(mine[:200], theirs[:280])
        lag = lag or 0
        exact = first + begin + lag * 0.05
        same = beside[1600 * lag:1600 * lag + len(sound)]
        theirs = theirs[lag:lag + len(mine)]
        holes = [round(n * 0.05, 2) for n, (a, b) in enumerate(zip(mine, theirs)) if b > 300 and a < b / 10]
        rest = shift(mine[-100:], loudness(beside)[max(0, lag + len(mine) - 140):lag + len(mine) + 40]) if len(mine) > 200 else (1, 40)
        a, b = read(recall, sound), read(recall, same)
        tail, tail_whole = read(recall, sound[-320000:]), read(recall, same[-320000:])
        kept_text = plain(" ".join(one[2] for one in entries if exact - 0.3 <= one[0] < exact + len(sound) / 32000 - 0.05))
        say("CLIP", LABEL, name, turn + 1, "| starts", round(exact - marks["pressed"], 2), "s after the click | long", round(len(sound) / 32000, 2), "s | gap to the one before", round(exact - before, 2) if before else "first", "| like the whole Mac", round(like, 3), "| shifted at its end by", round((rest[1] - 40) * 0.05, 2) if rest[1] is not None else "?", "s | places with under a tenth of the loudness", len(holes), holes[:12])
        say("   CLIP TEXT", LABEL, name, turn + 1, "| words Recall kept", len(kept_text), "| read again", len(a), "| whole Mac, same cut", len(b), "| last 10 s alone", len(tail), "whole Mac's", len(tail_whole))
        say("   CLIP LACKS", LABEL, name, turn + 1, "| Recall's text against its own clip read again:", lacks(a, kept_text) or "nothing", "| its clip against the whole Mac's:", lacks(b, a) or "nothing", "| the clip against its own last 10 s:", [one for one in lacks(tail, a[-(len(tail) + 6):]) if one] or "nothing")
        say("   CLIP QUIET", LABEL, name, turn + 1, "| last 5 s, clip and whole Mac, dB:", decibels(sound[-160000:]), decibels(same[-160000:]), "| longest quiet stretch from second 20 on:", quietest_stretch(sound, 20, len(sound) / 32000), "| whole Mac's:", quietest_stretch(same, 20, len(same) / 32000))
        half, half_whole = read(recall, sound[480000:]), read(recall, same[480000:])
        if len(sound) > 480000 + 64000 and any((lacks(b, kept_text), lacks(a, kept_text), lacks(half, kept_text[-(len(half) + 6):]), lacks(half_whole, kept_text[-(len(half_whole) + 6):]))):
            say("   CLIP HALF", LABEL, name, turn + 1, "| from second 15 by itself, not in Recall's text:", lacks(half, kept_text[-(len(half) + 6):]) or "nothing", "| not in the whole clip read again:", lacks(half, a[-(len(half) + 6):]) or "nothing", "| the whole Mac's from second 15, not in Recall's text:", lacks(half_whole, kept_text[-(len(half_whole) + 6):]) or "nothing")
            say("   CLIP TEXTS", LABEL, name, turn + 1, "| Recall:", " ".join(kept_text), "| clip read again:", " ".join(a), "| whole Mac, same cut:", " ".join(b), "| clip from second 15:", " ".join(half))
            if OLD.exists():
                x, y = read(recall, sound, old=True), read(recall, same, old=True)
                say("   CLIP IN 1.0.3", LABEL, name, turn + 1, "| the same clip lacks against the whole Mac's:", lacks(b, x) or "nothing", "| the whole Mac's same cut lacks against its own second half:", lacks(half_whole, y[-(len(half_whole) + 6):]) or "nothing", "| text:", " ".join(x))
        if turn == 1:
            cut = len(same) // 2 // 32000 * 32000
            control = read(recall, same[:cut] + b"\0" * 96000 + same[cut + 96000:])
            say("   CONTROL", LABEL, name, "3 s taken out on purpose, has to be named here:", lacks(b, control) or "NOT FOUND, the counting proves nothing")
        before = exact + len(sound) / 32000
        if turn == len(clips) - 1:
            last = max(((at, name_) for name_, at in scene.said.items() if name_ != "after"), default=(0, "nothing"))
            say("   LAST CLIP", LABEL, name, "| ends", round(marks["left"] - before, 2), "s before hanging up | the last sentence", last[1], "began", round(marks["left"] - last[0], 2), "s before and is", seconds(last[1]) if last[0] else 0, "s long | silence at the end of the page", scene.plan["setup"].get("quietAtEnd"), "s | the clip's last words:", " ".join(a[-8:]))
    for start, stream, text in entries:
        say("   ENTRY", LABEL, name, round(start - marks["pressed"], 2), text[:200])


def entries_of(scene, recall):
    """Only the text with its times, if the clips can't be fetched."""
    for start, stream, text in transcript(recall.data, scene.marks["pressed"] - 2, scene.marks["left"] + 2):
        say("   ENTRY", LABEL, scene.name, stream, round(start - scene.marks["pressed"], 2), text[:200])


def stops(scene, began, recall):
    """Whether the others' sound lasted until hanging up, and what stood in the log and on the Mac before it ended."""
    name, left = scene.name, scene.marks.get("left")
    if "pressed" not in scene.marks or not left:
        say("STOP", LABEL, name, "NOT MEASURED, no click or never hung up")
        return
    lines = [one for one in recall.log() if began <= one[0] <= left + 10]
    ends = [one for one in lines if one[1].startswith("call sound ended")]
    if not ends:
        say("STOP", LABEL, name, "NOT MEASURED, no line about the end")
        return
    at, text = ends[0]
    early = at < left - 1
    say("STOP", LABEL, name, "STOPPED EARLY" if early else "TO THE END", "|", text, "|", round(at - left, 1), "s from hanging up |", round(at - scene.marks["pressed"], 1), "s after the click")
    if early:
        say("   BEFORE THE STOP", LABEL, name, [(round(one - at, 1), line[:160]) for one, line in lines if at - 10 <= one <= at])
        say("   LOAD AT THE STOP", LABEL, name, [(round(one - at, 1), busy, top) for one, busy, top in load() if at - 12 <= one <= at + 4])
    gaps = [float(found[1]) for _, line in lines if (found := re.search(r"none started for ([0-9.]+) s", line))]
    say("   GAPS", LABEL, name, "checks that started 3 s late or more", len(gaps), "longest", max(gaps, default=0), "s | kept through an unclear moment", sum("kept through" in line for _, line in lines), "| of these looked too late", sum("kept through" in line and "looked too late" in line for _, line in lines))
    asked = [(at, float(found[1])) for at, line in lines if (found := re.search(r"screen permission took ([0-9.]+) ?ms", line))]
    say("   SCREEN PERMISSION", LABEL, name, "lines", len(asked), "| longest", max((one[1] for one in asked), default=0), "ms | of 1000 ms or more", sum(one[1] >= 1000 for one in asked), "| the five longest, seconds from the click and ms", [(round(at - scene.marks["pressed"], 1), one) for at, one in sorted(asked, key=lambda one: -one[1])[:5]])
    looks = [float(found[1]) for _, line in lines if (found := re.search(r"call looked at again after ([0-9.]+) s", line))]
    checks = [tuple(map(float, found.groups())) for _, line in lines if (found := re.search(r"call check waited ([0-9.]+) s, ran ([0-9.]+) s, came back after ([0-9.]+) s", line))]
    say("   LATE LOOKS", LABEL, name, "after 1.5 s or more", len(looks), "after 2.4 s or more", sum(one >= 2.4 for one in looks), "longest", max(looks, default=0), "s | checks of a second or more", len(checks), "| longest wait, run, return", [max((one[n] for one in checks), default=0) for n in range(3)], "s | most in all", round(max(map(sum, checks), default=0), 1), "s")


def load():
    """How busy the Mac was, every few seconds, with the programs that used the most."""
    try:
        parts = (logs / "load.txt").read_text().split("Processes: ")[2:]
    except OSError:
        return []
    rows = []
    for part in parts:
        at, idle = re.search(r"^(\d{4}/\d\d/\d\d \d\d:\d\d:\d\d)", part, re.M), re.search(r"([0-9.]+)% idle", part)
        if at and idle:
            top = re.findall(r"^\d+\s+(\S.*?)\s+([0-9.]+)\s*$", part, re.M)[:3]
            rows.append((time.mktime(time.strptime(at[1], "%Y/%m/%d %H:%M:%S")), round(100 - float(idle[1]), 1), " ".join(f"{name} {share}" for name, share in top)))
    return rows


def keep_file(name, content):
    if EVIDENCE:
        EVIDENCE.mkdir(exist_ok=True)
        (EVIDENCE / name).write_text(content)


def keep_evidence(recall, scenes):
    """Everything needed to answer the next question without a new call. Only made-up voices, and no key."""
    if not EVIDENCE:
        return
    EVIDENCE.mkdir(exist_ok=True)

    def sounds():
        for raw in sorted(work.glob("*.raw")):
            with wave.open(str(work / "keep.wav"), "wb") as sound:
                sound.setparams((1, 2, 16000, 0, "NONE", ""))
                sound.writeframes(raw.read_bytes())
            out("/usr/bin/afconvert", "-f", "flac", "-d", "flac", work / "keep.wav", EVIDENCE / f"{raw.stem}-whole-mac.flac", limit=120)

    def clips():
        rows, missing = [], 0
        for number in range(1, 600):
            file = EVIDENCE / f"clip-{number}.m4a"
            told = tool(recall, "audio", "export", number, "--out", file, limit=30)
            if told == "TIMED OUT":
                say("EVIDENCE", LABEL, "clips not looked up, no answer within 30 s at number", number)
                break
            missing = 0 if file.exists() else missing + 1
            if missing > 12:
                break
            if file.exists():
                rows.append(re.sub(r"/\S+/", "", told.replace("\n", " ")))
        keep_file("clips.txt", "\n".join(rows))

    def rows():
        keep_file("transcript.json", json.dumps([{"at": start, "side": side, "text": text} for start, side, text in transcript(recall.data, recall.began, time.time())], indent=1))

    def marks():
        keep_file("scenes.json", json.dumps([{"name": one.name, "began": began, "ended": getattr(one, "ended", None), "marks": one.marks, "said": one.said, "keeps from": one.kept[1].read_text().splitlines()[:1] if one.kept and one.kept[1].exists() else None} for one, began in scenes], indent=1))

    def log():
        keep_file("recall-log.txt", recall.whole_log())

    def lines():
        for file in logs.glob("*.txt"):
            if not file.name.endswith(("-browser.txt", "-more.txt")):
                shutil.copy(file, EVIDENCE / file.name)

    for part in (lines, sounds, marks) + ((log, rows, clips) if recall else ()):
        try:
            part()
        except Exception as error:
            say("EVIDENCE", LABEL, "without", part.__name__, type(error).__name__, str(error)[:200])
    kept_out = [file.read_bytes().strip() for file in [work / "data/server-token"] if file.exists()]
    for file in list(EVIDENCE.iterdir()):
        if any(secret and secret in file.read_bytes() for secret in kept_out):
            file.unlink()
            say("EVIDENCE", LABEL, "left out", file.name, "because it holds the test copy's key")
    say("EVIDENCE", LABEL, len(list(EVIDENCE.iterdir())), "files |", round(sum(file.stat().st_size for file in EVIDENCE.iterdir()) / 1e6, 1), "MB | clips", len(list(EVIDENCE.glob("clip-*.m4a"))), "| whole Mac", len(list(EVIDENCE.glob("*-whole-mac.flac"))))


def settle(waiting, recall, age):
    ready = [one for one in waiting if one[0].ended < time.time() - age]
    logged = list(recall.log()) if ready else []
    for one in ready:
        waiting.remove(one)
        try:
            score(one[0], one[1], recall, logged)
            if GROUP in ("stops", "turn", "no-yes", "left-out"):
                stops(one[0], one[1], recall)
            if getattr(one[0], "kept", None):
                try:
                    second_by_second(one[0], recall)
                except Exception as error:
                    say("SECONDS", LABEL, one[0].name, "NOT MEASURED", type(error).__name__, str(error)[:200])
                try:
                    sound_was_whole(one[0], recall)
                except Exception as error:
                    say("PART", LABEL, one[0].name, "whole Mac NOT READ", type(error).__name__, str(error)[:200])
                if one[0].plan.get("keeps"):
                    every_word(one[0], recall)
                if "pressed" not in one[0].marks or one[0].plan["kind"] != "page":
                    continue
                if not clips_open or GROUP in ("stops", "turn", "no-yes", "left-out"):
                    entries_of(one[0], recall)
                    continue
                try:
                    every_clip(one[0], recall)
                except Exception as error:
                    say("CLIPS", LABEL, one[0].name, "NOT MEASURED", type(error).__name__, str(error)[:300])
        except Exception as error:
            say("NOT SCORED", LABEL, one[0].name, type(error).__name__, str(error)[:200])
    return len(ready)


def check():
    say(out(HANDS, "access"))
    make_voices(json.loads((HERE / "answers.json").read_text()))
    logs.mkdir()
    listed, there, _, plays = devices()
    say(listed)
    if there and plays:
        other = next((line.split(" | ")[0].removeprefix("DEVICE ") for line in listed.splitlines() if line.startswith("DEVICE ") and not line.startswith(f"DEVICE {DRIVER} ") and not re.search(r"out 0\b", line)), None)
        say("OUTPUT back to", other, out(HANDS, "use-output", other) if other else "NOTHING")
    peak = 0.0
    if there:
        say(out(HANDS, "use-input", DRIVER))
        listener = start(HANDS, "level", 6, log=work / "level.txt")
        voice = start(bundled("Voice"), "voice", DRIVER, log=work / "voice.txt", talk=True)
        time.sleep(1)
        tell(voice, voices / "dictation.wav")
        listener.wait(20)
        end(voice)
        say((work / "level.txt").read_text().strip(), "|", (work / "voice.txt").read_text().strip())
        found = re.search(r"peak ([0-9.e-]+)", (work / "level.txt").read_text())
        peak = float(found[1]) if found else 0.0
    good = driver_line("the check") and peak > 0.01
    if there and devices()[3]:
        raise SystemExit("STOPPED_THE_OTHERS_WOULD_REACH_THE_MICROPHONE")
    (work / "my-side").write_text("yes" if good else "no")
    say("MY SIDE", "has a voice" if good else "IS SILENT, so nothing about it is proven")
    for path in (CHROME,):
        say("BROWSER", pathlib.Path(path).name, out(path, "--version"))


def sound():
    hosts = sorted({urllib.parse.urlsplit(address).hostname for address in (MEET, VIDEO)})
    key, certificate, pin = serve.make_certificate(hosts, work)
    pages = serve.Pages(work, key, certificate)
    quiet = {**MEETING, "openerFor": 25, "pieces": []}
    ways = [("a call with a microphone", "allowed", MEET, quiet), ("a call that only listens", "none", MEET, {**quiet, "microphone": False})]
    (work / "microphone").write_text("none")
    works = {}
    for turn, (name, more, address, setup) in enumerate(ways):
        if works:
            break
        profile, log, child = work / "profiles" / f"sound-{turn}", logs / f"sound-{turn}.txt", None
        arguments = serve.browser_arguments(hosts, pin, profile)
        pages.fetched.clear()
        pages.show(address, setup)
        try:
            child = open_browser(CHROME, profile, arguments, address, log)
            until = time.time() + 40
            while time.time() < until and not pages.seen("say"):
                if more == "allowed" and MICROPHONE_QUESTION.search(out(HANDS, "questions")):
                    say("   ALLOWED ON THIS TEST MAC", out(HANDS, "allow-chrome"))
                    time.sleep(1)
                time.sleep(0.2)
            time.sleep(0.5)
            heard = out(HANDS, "capture", child.pid, 8)
            alone = re.search(r"only the app: peak ([0-9.]+)", heard)
            if alone and float(alone[1]) > 0.01 and (more == "none" or pages.seen("microphone")):
                works[name] = True
                (work / "microphone").write_text(more)
            say("   PAGE FETCHED", pages.fetched[:12], "| happened", [one["event"] for one in pages.events][:12], "| questions on the screen", out(HANDS, "questions").replace("\n", " | ")[:500])
            say("SOUND CHECK", LABEL, name, "| the page speaks", bool(pages.seen("say")), "| microphone", [one.get("label") or one.get("error") for one in pages.seen("microphone") + pages.seen("microphone failed")] or "not opened", "|", heard.replace("\n", " | "), "| energy arrived in the page", [round(one.get("energy") or 0, 3) for one in pages.seen("arrived")][:3])
        except Exception as error:
            say("SOUND CHECK", LABEL, name, "broke:", type(error).__name__, str(error)[:200])
        if child:
            end(child)
        time.sleep(3)
    (work / "way").write_text("macos")
    say("WAY", LABEL, "the browser is", "opened by macOS" if (work / "way").read_text() == "macos" else "started by the script", "| its sound alone can be heard", list(works) or False, "" if works else "| NOTHING ABOUT THE OTHERS IS PROVEN")
    if not works:
        raise SystemExit("STOPPED_CHROME_ALONE_IS_SILENT")
    if MICROPHONE_QUESTION.search(out(HANDS, "questions")):
        raise SystemExit("STOPPED_THE_MICROPHONE_QUESTION_IS_STILL_OPEN")


def run():
    answers = json.loads((HERE / "answers.json").read_text())
    scenes = GROUPS[GROUP]
    hosts = sorted({urllib.parse.urlsplit(address).hostname for address in (ROOM, MEET, SECOND, VIDEO, QUIET)})
    key, certificate, pin = serve.make_certificate(hosts, work)
    pages = serve.Pages(work, key, certificate)
    voice = start(bundled("Voice"), "voice", DRIVER, log=logs / "voice.txt", talk=True) if (work / "my-side").read_text() == "yes" else None
    start(HANDS, "users", log=logs / "users.txt")
    start("/usr/bin/top", "-l", "0", "-s", "3", "-n", "6", "-stats", "pid,command,cpu", "-o", "cpu", log=logs / "load.txt")
    recall, scenes_done = None, []
    try:
        recall = Recall(os.environ.get("ANY_CALL_PRIVATE", "0") == "1")
        all_scenes(scenes, recall, pages, hosts, pin, answers, voice, scenes_done)
    finally:
        keep_evidence(recall, scenes_done)


def all_scenes(scenes, recall, pages, hosts, pin, answers, voice, scenes_done):
    waiting, done = [], 0
    began = time.time()
    for name in scenes:
        if time.time() > began + 2400:
            say("NO TIME LEFT for", name)
            continue
        driver_line(name)
        scene = Scene(name, recall, pages, lambda profile: serve.browser_arguments(hosts, pin, profile), answers, voice)
        try:
            at = scene.run()
        except Exception as error:
            say("   CONTROL FAILED", name, type(error).__name__, str(error)[:200])
            scene.close()
            at = None
        if scene.first:
            waiting.append((scene.first, scene.first_began))
            scenes_done.append((scene.first, scene.first_began))
        if at:
            waiting.append((scene, at))
        scenes_done.append((scene, at))
        done += settle(waiting, recall, 75)
        if recall.process.poll() is not None:
            say("RECALL ENDED BY ITSELF during", name)
            break
    time.sleep(75)
    done += settle(waiting, recall, 0)
    say("USERS OF SOUND", "".join("\n   " + one for one in sorted({part for line in (logs / "users.txt").read_text().splitlines() if line.startswith("USERS ") for part in line.split(" ", 2)[2].split(" | ")})[:30]))
    say("LAST", LABEL, recall.sound(), "| Recall still runs", recall.process.poll() is None, "| calls and scenes scored", done, "| planned", len(scenes))


try:
    {"check": check, "sound": sound, "run": run}[STEP]()
finally:
    for child in reversed(held):
        end(child)
