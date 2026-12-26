import base64, datetime, difflib, hashlib, http.server, json, os, pathlib, plistlib, re, shutil, signal, ssl, subprocess, sys, tempfile, threading, time, urllib.parse, urllib.request, wave

HERE = pathlib.Path(__file__).resolve().parent
PLACE = json.loads((HERE / "place.json").read_text())
RECALL = "/Applications/Recall.app"
CHROME = "/Applications/Google Chrome.app"
SERVICE = "test.example.browser-call"
ADDRESS = "https://app.zoom.us/wc/90000000001/start"
HOST = urllib.parse.urlsplit(ADDRESS).hostname
PAGES, SERVER = 8443, 48773
ENDS, LONGEST_CLEANING = 900, 60
TYPES = {".html": "text/html; charset=utf-8", ".js": "text/javascript; charset=utf-8", ".wav": "audio/wav"}
SAME = {"fourteen": "14", "twelve": "12", "eleven": "11", "ten": "10", "eight": "8", "seven": "7", "two": "2"}
OFF = ["-SUEnableAutomaticChecks", "NO", "-SUAutomaticallyUpdate", "NO"]
BEGAN = time.time()


def left_over(spare):
    """Seconds until the time is up, without the part still needed."""
    return max(10, BEGAN + ENDS - spare - time.time())


def say(*parts):
    try:
        with open(HERE / "result.txt", "a") as file:
            file.write(" ".join([time.strftime("%H:%M:%S"), *map(str, parts)]) + "\n")
    except OSError:
        pass


def out(*command, limit=20, **more):
    try:
        done = subprocess.run([str(one) for one in command], stdin=subprocess.DEVNULL, capture_output=True, text=True, errors="replace", timeout=limit, **more)
        return (done.stdout + done.stderr).strip()
    except subprocess.TimeoutExpired:
        return "TIMED OUT"
    except OSError as error:
        return f"NOT STARTED {type(error).__name__}"


def stop(why):
    say("STOPPED", why)
    raise SystemExit(5)


def refuse(why):
    """A second start says no in a file of its own, so it can't write into the first one's result."""
    with open(HERE / "refused.txt", "a") as file:
        file.write(f"{time.strftime('%H:%M:%S')} REFUSED {why}\n")
    print("REFUSED", why, flush=True)
    raise SystemExit(6)


def settings():
    """The usual Recall's saved settings, only read, to see afterwards that nothing changed."""
    try:
        return plistlib.loads(subprocess.run(["/usr/bin/defaults", "export", PLACE["recall"], "-"], stdin=subprocess.DEVNULL, capture_output=True, timeout=20).stdout)
    except (OSError, ValueError, subprocess.SubprocessError, plistlib.InvalidFileException):
        return None


def programs():
    found = {}
    for line in out("/bin/ps", "-axww", "-o", "pid=,command=").splitlines():
        number, _, command = line.strip().partition(" ")
        if number.isdigit():
            found[int(number)] = command.strip()
    if os.getpid() not in found:
        raise RuntimeError("the list of programs can't be read")
    return found


def is_ours(command, folder):
    """Only Recall, Chrome and the window watcher, by their full program path, and only if started with this folder."""
    return command.startswith(f"{folder}/Look.app/Contents/MacOS/") or command.startswith((f"{RECALL}/Contents/", f"{CHROME}/Contents/")) and f"{folder}/" in command


def is_call(command):
    return bool(re.search(r"/call\.py (run|page|run-microphone) |^\S*[Pp]ython\S* .*call\.py (run|page|run-microphone) ", command))


def environment(folder):
    return {"RECALL_DATA_DIR": f"{folder}/data", "RECALL_MODELS_DIR": f"{folder}/models", "RECALL_KEYCHAIN_SERVICE": SERVICE}


def recall_quits(folder):
    return out(f"{RECALL}/Contents/MacOS/recall", "quit", "--wait", "20", limit=30, env=dict(os.environ, **environment(folder)))


def clean(folder):
    """The only place that removes anything. Runs in a program of its own, after the call has ended or its time is up."""
    state = {"quiet": 0, "removed": 0, "keys": "not looked"}

    def tells_all():
        (folder / "stop").touch()

    def quits():
        if (folder / "data/app-status.json").exists():
            say("QUIT", recall_quits(folder).replace("\n", " ")[:200])

    def closes():
        begin = time.time()
        while time.time() < begin + LONGEST_CLEANING and state["quiet"] < 6:
            try:
                left = [pid for pid, command in programs().items() if is_ours(command, folder) and pid != os.getpid()]
            except RuntimeError:
                time.sleep(1)
                continue
            state["quiet"] = 0 if left else state["quiet"] + 1
            for pid in left:
                try:
                    os.kill(pid, signal.SIGTERM if time.time() < begin + 25 else signal.SIGKILL)
                except (ProcessLookupError, PermissionError):
                    pass
            time.sleep(1)

    def removes_folder():
        for _ in range(3):
            shutil.rmtree(folder, ignore_errors=True)
            if not folder.exists():
                return
            time.sleep(1)

    def removes_keys():
        while state["removed"] < 10:
            said = out("/usr/bin/security", "delete-generic-password", "-s", SERVICE, limit=10)
            if "could not be found" in said:
                state["keys"] = "none left"
                return
            if "password has been deleted" not in said:
                state["keys"] = "NOT SURE: " + said.replace("\n", " ")[:120]
                return
            state["removed"] += 1

    def looks():
        recalls = [command[:120] for command in programs().values() if "/Recall.app/Contents/MacOS/RecallApp" in command or "/Recall.app/Contents/MacOS/recall index worker" in command]
        say("CLEAN nothing of ours runs", state["quiet"] >= 6, "| folder removed", not folder.exists(), "| keys of the made-up history removed", state["removed"], state["keys"], "| any Recall left", recalls or "none")
        if state["quiet"] < 6 or folder.exists() or state["keys"] != "none left":
            say("SOMETHING STAYED, run air.sh clean before anybody opens Recall")

    for step in (tells_all, quits, closes, removes_folder, removes_keys, looks):
        try:
            step()
        except Exception as error:
            say("CLEANING", step.__name__, "broke:", type(error).__name__, str(error)[:160])
    say("END")


def watch(number, name):
    for one in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
        signal.signal(one, signal.SIG_IGN)
    folder, until = pathlib.Path("/private/tmp") / name, time.time() + ENDS
    if not re.fullmatch(r"browser-call-[A-Za-z0-9_]{8}", name) or folder.is_symlink() or not folder.is_dir():
        return
    sys.stdin.buffer.read(1)
    print("WATCHING", flush=True)
    while time.time() < until:
        try:
            if not is_call(programs().get(number, "")):
                break
        except RuntimeError:
            pass
        time.sleep(1)
    else:
        say("TIME IS UP")
        try:
            if is_call(programs().get(number, "")):
                os.kill(number, signal.SIGKILL)
        except (ProcessLookupError, RuntimeError):
            pass
    clean(folder)


class Pages:
    def __init__(self, folder, setup):
        self.setup, self.orders, self.events, self.fetched, self.lock = setup, [], [], [], threading.Lock()
        key, certificate = folder / "key.pem", folder / "certificate.pem"
        subprocess.run(["/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2", "-subj", "/CN=made-up", "-addext", f"subjectAltName=DNS:{HOST}", "-keyout", str(key), "-out", str(certificate)], check=True, capture_output=True, timeout=60)
        public = subprocess.run(["/usr/bin/openssl", "x509", "-in", str(certificate), "-pubkey", "-noout"], check=True, capture_output=True, timeout=60).stdout
        der = subprocess.run(["/usr/bin/openssl", "pkey", "-pubin", "-outform", "der"], input=public, check=True, capture_output=True, timeout=60).stdout
        self.pin = base64.b64encode(hashlib.sha256(der).digest()).decode()
        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", PAGES), self.handler())
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(certificate, key)
        self.server.socket = context.wrap_socket(self.server.socket, server_side=True, do_handshake_on_connect=False)
        self.server.handle_error = lambda *parts: None
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def order(self, name):
        with self.lock:
            self.orders.append(name)

    def seen(self, event, **wanted):
        with self.lock:
            return [one for one in self.events if one["event"] == event and all(one.get(key) == value for key, value in wanted.items())]

    def handler(pages):
        class Handler(http.server.BaseHTTPRequestHandler):
            def reply(self, body, kind, status=200):
                self.send_response(status)
                self.send_header("Content-Type", kind)
                self.send_header("Content-Length", str(len(body)))
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                self.wfile.write(body)

            def do_GET(self):
                wanted = urllib.parse.urlsplit(self.path).path
                if wanted == "/made-up/next":
                    with pages.lock:
                        orders, pages.orders = pages.orders, []
                    return self.reply(json.dumps(orders).encode(), "application/json")
                pages.fetched.append(wanted)
                if wanted == "/made-up/setup.json":
                    return self.reply(json.dumps(pages.setup).encode(), "application/json")
                if wanted == urllib.parse.urlsplit(ADDRESS).path:
                    file = HERE / "pages/call.html"
                elif wanted == "/made-up/call.js":
                    file = HERE / "pages/call.js"
                elif wanted.startswith("/made-up/voice/"):
                    file = HERE / "voices" / pathlib.PurePosixPath(wanted).name
                else:
                    return self.reply(b"", "text/plain", 404)
                if not file.is_file():
                    return self.reply(b"", "text/plain", 404)
                self.reply(file.read_bytes(), TYPES[file.suffix])

            def do_POST(self):
                body = self.rfile.read(min(int(self.headers.get("Content-Length") or 0), 10_000))
                if self.path != "/made-up/log":
                    return self.reply(b"", "text/plain", 404)
                with pages.lock:
                    pages.events.append(json.loads(body))
                self.reply(b"", "text/plain")

            def log_message(self, *parts):
                pass

        return Handler


def status(folder):
    try:
        return json.loads((folder / "data/app-status.json").read_text())
    except (OSError, ValueError):
        return {}


def sound(folder):
    return [line.replace("\n", " ") for line in status(folder).get("sources") or [] if line.startswith("Audio")]


def hears_others(folder):
    return any("system recording" in line and "system recording (silenced" not in line for line in sound(folder))


def silenced(folder):
    return any("(silenced" in line for line in sound(folder))


def when(text):
    return datetime.datetime.fromisoformat(text.replace("Z", "+00:00")).timestamp()


def stamp(moment):
    return datetime.datetime.fromtimestamp(moment, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def transcript(folder, since, until):
    found, at = {}, since
    for _ in range(100):
        request = urllib.request.Request(f"http://127.0.0.1:{SERVER}/v1/transcript?" + urllib.parse.urlencode({"since": stamp(at), "until": stamp(until), "limit": 200}), headers={"Authorization": "Bearer " + (folder / "data/server-token").read_text().strip()})
        with urllib.request.urlopen(request, timeout=60) as reply:
            page = json.loads(reply.read())
        for one in page["entries"]:
            found[(when(one["startedAt"]), one.get("stream"), one["text"])] = True
        if not page.get("hasMore"):
            break
        at = max(at + 1, when(page["nextSince"]))
    return sorted(found, key=lambda one: one[0])


def plain(text):
    return [SAME.get(word, word) for word in re.sub(r"[^a-z0-9' ]+", " ", text.lower().replace("’", "'")).split()]


def seconds(name):
    with wave.open(str(HERE / "voices" / f"{name}.wav")) as file:
        return file.getnframes() / file.getframerate()


def windows(folder):
    try:
        return [line.split(" ", 2) for line in (folder / "windows.txt").read_text().splitlines() if line.count(" ") >= 2]
    except OSError:
        return []


def questions(folder):
    return [row[2] for row in windows(folder) if row[1] == "SHOWN" and " Recall " not in f" {row[2]} "]


def screen(folder, since=0):
    """Whether the screen slept or locked, or the screen saver ran."""
    return [f"{row[1]} {row[2]}" for row in windows(folder) if row[1] == "SCREEN" and row[2] != "on" and float(row[0]) >= since]


def checks(revision, only_page):
    running = programs()
    if any(number != os.getpid() and re.search(r"call\.py (run|page|run-microphone|watch)\b", command) and "ython" in command for number, command in running.items()):
        refuse("an earlier call or its cleaning still runs, wait for its END")
    if (HERE / "result.txt").exists():
        (HERE / "result.txt").rename(HERE / f"result-until-{time.strftime('%d-%H%M%S')}.txt")
    say("NEW RUN", sys.argv[1], revision)
    if pathlib.Path.home().name != PLACE["user"] or out("/usr/sbin/sysctl", "-n", "hw.model") in PLACE["never"] or any(os.environ.get(name) != value for name, value in PLACE["needs"].items()):
        stop("not the Mac this is for")
    say("START macOS", out("/usr/bin/sw_vers", "-productVersion"), out("/usr/bin/sw_vers", "-buildVersion"))
    if out("/usr/bin/stat", "-f", "%Su", "/dev/console") != PLACE["user"]:
        stop("another account is at the screen")
    if '"CGSSessionScreenIsLocked"=Yes' in out("/usr/sbin/ioreg", "-n", "Root", "-d1"):
        stop("the screen is locked")
    for sign, name in (("/Recall.app/Contents/MacOS/", "Recall"), ("update-guard", "the update guard"), ("/Google Chrome.app/Contents/", "Chrome")):
        if any(sign in command for command in running.values()):
            stop(f"{name} is running")
    try:
        info = plistlib.loads(pathlib.Path(RECALL, "Contents/Info.plist").read_bytes())
    except (OSError, ValueError):
        stop("Recall isn't installed")
    say("RECALL", info.get("CFBundleShortVersionString"), info.get("CFBundleIdentifier"), info.get("RecallRevision"), "| marked as a test", "RecallVerificationOnly" in info)
    if info.get("RecallRevision") != revision or info.get("CFBundleIdentifier") != PLACE["recall"] or "RecallVerificationOnly" in info:
        if only_page:
            say("NOTE another Recall is installed than the one asked for")
        else:
            stop("another Recall is installed than the one asked for")
    if said := out("/usr/bin/codesign", "--verify", "--deep", "--strict", RECALL, limit=60):
        stop("Recall isn't whole: " + said[:200])
    if not pathlib.Path(CHROME).is_dir():
        stop("Chrome isn't installed")
    mark = out("/usr/bin/xattr", "-p", "com.apple.quarantine", CHROME)
    flags = re.match(r"([0-9a-fA-F]{4});", mark)
    if "No such xattr" not in mark and not (flags and int(flags[1], 16) & 0x40):
        stop("macOS would ask whether Chrome may be opened")
    say("CHROME", out("/usr/bin/defaults", "read", CHROME + "/Contents/Info", "CFBundleShortVersionString"))
    loudness = out("/usr/bin/osascript", "-e", "get volume settings")
    say("VOLUME", loudness)
    if "output muted:true" not in loudness and "output volume:0," not in loudness:
        stop("this Mac isn't silent, nobody agreed to sound")
    for port in (PAGES, SERVER):
        if out("/usr/sbin/lsof", "-nP", f"-iTCP:{port}", "-sTCP:LISTEN", "-t"):
            stop(f"something already listens on {port}")
    if shutil.disk_usage("/private/tmp").free < 10_000_000_000:
        stop("too little space")
    say("SCREEN sleeps after", (re.findall(r"^\s*displaysleep\s+(\d+)", out("/usr/bin/pmset", "-g"), re.M) or ["?"])[0], "minutes, screen saver after", out("/usr/bin/defaults", "-currentHost", "read", "com.apple.screensaver", "idleTime")[-60:], "seconds")
    if not only_page:
        saved = settings()
        if saved is None:
            stop("the usual Recall's settings can't be read, so nobody could see a change")
        if "com.google.Chrome" in (saved.get("neverAskAboutCalls") or {}):
            stop("Recall was told never to ask about Google Chrome")
    return loudness


def opens_recall(folder):
    data = folder / "data"
    data.mkdir(mode=0o700)
    for name, content in (
        ("lock-check.json", {"build": out("/usr/sbin/sysctl", "-n", "kern.osversion"), "learnedAt": stamp(time.time())}),
        ("config.json", {"hotKeys": {"pause": "", "callMode": "", "search": "", "context": ""}, "server": {"enabled": True, "port": SERVER}}),
        ("onboarding.json", {"skipped": [], "isRelease": True}),
        ("control.json", {"paused": False, "callMode": False, "visualRecordEnabled": False}),
    ):
        (data / name).write_text(json.dumps(content))
        (data / name).chmod(0o600)
    more = [part for name, value in environment(folder).items() for part in ("--env", f"{name}={value}")]
    arguments = [*OFF, *PLACE["switch"], "-meetingNotesPreference.other", "ask", "-browserCallFolder", f"{folder}/data"]
    if PLACE.get("direct"):
        subprocess.Popen([f"{RECALL}/Contents/MacOS/RecallApp", *arguments], env=dict(os.environ, **environment(folder)), stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    say("OPEN Recall |", "by the script" if PLACE.get("direct") else out("/usr/bin/open", "-g", RECALL, *more, "--args", *arguments) or "nothing said")
    until = time.time() + 90
    while time.time() < until:
        if status(folder).get("state") == "recording" and any("mic recording" in line for line in sound(folder)):
            break
        time.sleep(1)
    say("RECALL SAYS", status(folder).get("state"), str(status(folder).get("message"))[:200], "|", sound(folder))
    if not any(command.startswith(f"{RECALL}/Contents/MacOS/RecallApp ") and is_ours(command, folder) for command in programs().values()):
        stop("Recall didn't open")
    if status(folder).get("state") != "recording":
        stop("Recall isn't recording")
    if asked := questions(folder):
        stop("macOS shows something, nobody clicks: " + ", ".join(asked[:4]))


def opens_chrome(folder, pages, microphone=False):
    options = (["--use-fake-ui-for-media-stream"] if microphone else []) + [f"--user-data-dir={folder}/profile", f"--host-resolver-rules=MAP {HOST} 127.0.0.1:{PAGES},MAP * ~NOTFOUND", f"--ignore-certificate-errors-spki-list={pages.pin}", "--autoplay-policy=no-user-gesture-required", "--no-first-run", "--no-default-browser-check", "--disable-sync", "--disable-background-networking", "--disable-component-update", "--use-mock-keychain", "--disable-features=WebRtcHideLocalIpsWithMdns,MediaRouter", "--new-window"]
    say("OPEN Chrome |", out("/usr/bin/open", "-n", "-a", CHROME, "--args", *options, ADDRESS) or "nothing said")


def setup_for(spoken, microphone=False):
    openers, pieces = spoken["openers"], spoken["pieces"]
    yours = [{"id": one["id"], "side": "you", "seconds": one["seconds"], "text": one["text"]} for one in spoken["yours"]] if microphone else []
    return {"page": "call.html", "kind": "call", "title": "Made-up meeting", "leave": "Leave", "microphone": microphone, "connectsEarly": False, "openerFor": 100, "openers": [one["id"] for one in openers], "openerPause": 0.1, "quietAtStart": 0, "pause": 0.3, "quietAtEnd": 1, "leavesByItself": False, "pieces": [{"id": one["id"], "side": "others", "seconds": seconds(one["id"])} for one in pieces] + yours}


def closes_chrome(folder):
    for pid, command in programs().items():
        if command.startswith(f"{CHROME}/Contents/") and is_ours(command, folder):
            try:
                os.kill(pid, signal.SIGTERM)
            except (ProcessLookupError, PermissionError):
                pass


def call(folder, spoken, microphone):
    pages, marks = Pages(folder, setup_for(spoken, microphone)), {}
    opens_chrome(folder, pages, microphone)
    until = time.time() + (120 if microphone else 40)
    while time.time() < until and not pages.seen("say"):
        time.sleep(0.2)
    say("PAGE fetched", pages.fetched[:8], "| happened", [one["event"] for one in pages.events][:10])
    if not pages.seen("say"):
        say("NOT MEASURED the page never played | on the screen:", questions(folder)[:4] or "no question")
        return None
    began = pages.seen("say")[0]["at"]
    before = {row[2] for row in windows(folder) if float(row[0]) < began}
    asked_before = len(questions(folder))

    def disturbed():
        if new := questions(folder)[asked_before:]:
            return "macOS asked something during the call: " + ", ".join(new[:4])
        if seen := screen(folder, began):
            return "the screen slept or locked: " + ", ".join(seen[:4])
        return None

    def ends(why):
        say("NOT MEASURED", why)
        pages.order("leave")
        time.sleep(1)
        closes_chrome(folder)

    while time.time() < began + 90 and not hears_others(folder):
        if why := disturbed():
            ends(why)
            return None
        time.sleep(0.1)
    if not hears_others(folder):
        say("NOT MEASURED Recall didn't record the browser within 90 s, so nobody clicked or it didn't ask | Recall's windows:", [row for row in windows(folder) if row[2] not in before][:8])
        pages.order("leave")
        time.sleep(1)
        closes_chrome(folder)
        return None
    marks["on"] = time.time()
    shown = [row for row in windows(folder) if row[1] == "SHOWN" and " Recall " in f" {row[2]} " and began - 1 <= float(row[0]) <= marks["on"] and int(row[2].split(" ")[2].split("x")[1]) > 40]
    if shown:
        number = shown[0][2].split(" ")[0]
        gone = [float(row[0]) for row in windows(folder) if row[1] == "GONE" and row[2].split(" ")[0] == number]
        marks["asked"], marks["clicked"] = float(shown[0][0]), gone[0] if gone else None
        say("CARD", round(marks["asked"] - began, 1), "s after the first word |", shown[0][2], "| gone", round(gone[0] - marks["asked"], 1) if gone else "not seen", "s later")
    say("RECALL HEARS THE BROWSER", round(marks["on"] - (marks.get("clicked") or marks["on"]), 1), "s after the click |", sound(folder))
    time.sleep(12)
    pages.order("go")
    until = time.time() + min(260, left_over(240))
    lost = mute = 0
    while time.time() < until and not pages.seen("all said"):
        lost += not hears_others(folder)
        mute += silenced(folder)
        if why := disturbed():
            ends(why)
            return None
        time.sleep(0.5)
    say("PAGE all said", bool(pages.seen("all said")), "| looks at which Recall didn't save the browser's sound", lost, "| of these silenced by Recall itself", mute, "|", sound(folder))
    pages.order("leave")
    until = time.time() + 5
    while time.time() < until and not pages.seen("hung up"):
        time.sleep(0.2)
    marks["left"] = (pages.seen("hung up") or [{"at": time.time()}])[0]["at"]
    closes_chrome(folder)
    if microphone:
        say("PAGE microphone", "open" if pages.seen("microphone") else "not open, so only what Recall itself heard counts")
    marks["yours"] = pages.seen("silence")
    marks["said"], marks["playing"], marks["complete"] = pages.seen("say"), pages.seen("playing"), bool(pages.seen("all said"))
    return marks


def written(folder, marks):
    found, same, until = [], 0, time.time() + min(180, left_over(120))
    while time.time() < until and same < 9:
        time.sleep(5)
        now = transcript(folder, marks["on"] - 20, marks["left"] + 5)
        same, found = same + 1 if any(one[1] == "system" for one in now) and now == found else 0, now
    return found


def matched(truth, ours):
    """Which spoken words were written, each one on its own and in order."""
    have = set()
    for block in difflib.SequenceMatcher(None, truth, ours, autojunk=False).get_matching_blocks():
        have |= set(range(block.a, block.a + block.size))
    return have


def judge(truth, place, ours, model, clicked, first_sound):
    """Every missing word on its own. It counts if it was said after Recall's first sound and the model reads it from the clean voices."""
    have, reads = matched(truth, ours), matched(truth, model)
    rows, run = [], []
    for n in [*range(len(truth)), None]:
        if n is not None and n not in have and place[n] >= clicked:
            run.append(n)
            continue
        if run:
            a, b = run[0], run[-1] + 1
            spot = "BEFORE RECALL'S FIRST SOUND" if place[run[-1]] < first_sound else "END" if a >= len(truth) - 4 else "START" if place[a] < first_sound + 2 else "MIDDLE"
            counted = [one for one in run if one in reads and place[one] >= first_sound] if spot in ("START", "MIDDLE") else []
            rows.append((spot, a, b, counted, [one for one in run if one not in reads]))
        run = []
    return rows, len(reads)


def in_order(sentence, near):
    have = matched(sentence, near)
    return [word for n, word in enumerate(sentence) if n not in have]


def my_side(spoken, marks, found, clicked):
    mine = [one for one in found if one[1] == "mic" and clicked <= one[0] <= marks["left"]]
    for one in marks["yours"]:
        text = plain(next(part["text"] for part in spoken["yours"] if part["id"] == one["id"]))
        near = plain(" ".join(part[2] for part in mine if one["at"] - 30 <= part[0] <= one["at"] + 15))
        say("MY SIDE", one["id"], "| words in the sentence", len(text), "| not in Recall, in this order:", " ".join(in_order(text, near)) or "none")
    say("MICROPHONE entries during the call", len(mine), "| words", len(plain(" ".join(one[2] for one in mine))))


def compare(folder, spoken, marks, found):
    texts = {one["id"]: one["text"] for one in [*spoken["openers"], *spoken["pieces"]]}
    clicked = marks.get("clicked") or marks["on"]
    system = [one for one in found if one[1] == "system"]
    ours = plain(" ".join(one[2] for one in system))
    for one in system:
        say("ENTRY", round(one[0] - clicked, 1), one[2])
    if marks["yours"]:
        my_side(spoken, marks, found, clicked)
    else:
        mine = [one for one in found if one[1] == "mic" and clicked <= one[0] <= marks["left"]]
        say("MICROPHONE entries during the call", len(mine), "| words", len(plain(" ".join(one[2] for one in mine))))
    say("QUIT Recall", recall_quits(folder).replace("\n", " ")[:160])
    if not system or not marks["complete"]:
        say("NOT MEASURED | Recall's entries", len(system), "| the page said everything", marks["complete"])
        return
    still = [one for one in marks["playing"] if one["at"] > clicked]
    broken = [round(a["at"] - clicked, 1) for a, b in zip(still, still[1:]) if b["at"] - a["at"] > 2.5 or b["time"] - a["time"] < 0.5 * (b["at"] - a["at"])]
    late = not still or marks["left"] - still[-1]["at"] > 2.5 or still[0]["at"] - clicked > 2.5
    say("PAGE played every second", not broken and not late, "| lines", len(still), "| broken at", broken[:10] or "no place")
    said = [one for one in marks["said"] if one["at"] + one["seconds"] > clicked - 1]
    truth, place = [], []
    for one in said:
        words = plain(texts[one["id"]])
        truth += words
        place += [one["at"] + one["seconds"] * (n + 0.5) / len(words) for n in range(len(words))]
    say("SAID", " ".join(truth))
    say("RECALL", " ".join(ours))
    file = folder / "spoken.wav"
    with wave.open(str(file), "wb") as sound_file:
        sound_file.setparams((1, 2, 48000, 0, "NONE", ""))
        for one in said:
            with wave.open(str(HERE / "voices" / f"{one['id']}.wav")) as part:
                sound_file.writeframes(part.readframes(part.getnframes()) + b"\0\0" * 14400)
    heard = out(f"{RECALL}/Contents/MacOS/recall", "transcribe", file, "--chunk-seconds", "30", "--no-speakers", "--json", limit=min(240, left_over(20)), env=dict(os.environ, **{**environment(folder), "RECALL_DATA_DIR": f"{folder}/other-data", "RECALL_KEYCHAIN_SERVICE": SERVICE}))
    model = plain(" ".join(json.loads(f'"{text}"') for text in re.findall(r'"text"\s*:\s*"((?:[^"\\]|\\.)*)"', heard)))
    say("MODEL", " ".join(model) or heard[:200])
    rows, reads = judge(truth, place, ours, model, clicked, system[0][0])
    say("WORDS said", len(truth), "| Recall", len(ours), "| the model from the clean voices", len(model), "| of them right", reads)
    say("FIRST Recall's first sound", round(system[0][0] - clicked, 2), "s after the click" if marks.get("clicked") else "s after Recall began to hear the browser, the click wasn't seen", "| seconds of call from there", round(marks["left"] - system[0][0], 1), "| begins with:", " ".join(ours[:10]))
    total = 0
    for spot, a, b, counted, unread in rows:
        total += len(counted)
        say("  MISSING", spot, f"at {place[a] - clicked:.1f} s", "| said:", " ".join(truth[a:b]), "| after:", " ".join(truth[max(0, a - 4):a]), "| these count:", " ".join(truth[one] for one in counted) or "none", "| the model misses these in the clean voices too:", " ".join(truth[one] for one in unread) or "none")
    if reads < 0.9 * len(truth):
        say("NOT MEASURED the model read only", reads, "of", len(truth), "words from the clean voices, so no word can be excused or counted")
    elif broken or late:
        say("NOT MEASURED the page didn't play every second")
    else:
        say("RESULT words that count as missing", total, "" if total else "| EVERY WORD AFTER RECALL'S FIRST SOUND IS THERE", "| at the end or before the first sound, reported only:", sum(b - a for spot, a, b, _, _ in rows if spot in ("END", "BEFORE RECALL'S FIRST SOUND")))


def tries_page(folder, spoken):
    pages = Pages(folder, setup_for(spoken))
    opens_chrome(folder, pages)
    until = time.time() + 40
    while time.time() < until and not pages.seen("say"):
        time.sleep(0.2)
    time.sleep(15)
    lines = pages.seen("playing")
    say("PAGE fetched", pages.fetched[:8], "| happened", [one["event"] for one in pages.events if one["event"] != "playing"][:10])
    good = bool(pages.seen("say")) and len(lines) > 8 and lines[-1]["time"] > lines[0]["time"] and not questions(folder)
    say("PAGE", "PLAYS and macOS asks nothing" if good else "NOT GOOD", "| seconds of sound", round(lines[-1]["time"] - lines[0]["time"], 1) if lines else 0, "| on the screen:", questions(folder)[:4] or "no question")
    pages.order("leave")
    time.sleep(2)


def main(revision, only_page, microphone):
    try:
        loudness = checks(revision, only_page)
        spoken, before = json.loads((HERE / "spoken.json").read_text()), settings()
    except SystemExit as ended:
        if ended.code == 5:
            say("END nothing was opened")
        raise
    except Exception as error:
        say("BROKE before the start", type(error).__name__, str(error)[:300])
        say("END nothing was opened")
        return
    folder = pathlib.Path(tempfile.mkdtemp(prefix="browser-call-", dir="/private/tmp"))
    watcher = subprocess.Popen([sys.executable, "-I", "-B", str(HERE / "call.py"), "watch", str(os.getpid()), folder.name], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, start_new_session=True)
    watcher.stdin.write(b"x")
    watcher.stdin.close()
    if watcher.stdout.readline() != b"WATCHING\n":
        shutil.rmtree(folder, ignore_errors=True)
        say("STOPPED nobody would clean up")
        say("END nothing was opened")
        raise SystemExit(5)
    try:
        looker = folder / "Look.app"
        shutil.copytree(HERE / "Look.app", looker)
        (folder / "windows.txt").touch()
        out("/usr/bin/open", "-n", "-g", "-a", looker, "--stdout", folder / "windows.txt", "--args", folder / "stop", ENDS)
        time.sleep(2)
        if not any(command.startswith(f"{looker}/") for command in programs().values()):
            stop("the window watcher didn't open")
        if asked := questions(folder):
            stop("something is already on the screen: " + ", ".join(asked[:4]))
        if only_page:
            tries_page(folder, spoken)
            return
        opens_recall(folder)
        marks = call(folder, spoken, microphone)
        if marks:
            compare(folder, spoken, marks, written(folder, marks))
        say("ON THE SCREEN besides Recall:", questions(folder)[:6] or "nothing asked")
        say("MODELS folder:", sorted(one.name for one in (folder / "models").rglob("*"))[:5] if (folder / "models").exists() else "not made, nothing downloaded there")
        after = settings()
        say("SETTINGS of the usual Recall that changed:", "can't be read" if after is None else sorted(key for key in {*before, *after} if before.get(key) != after.get(key)) or "none")
        say("VOLUME unchanged", loudness == out("/usr/bin/osascript", "-e", "get volume settings"))
    except Exception as error:
        say("BROKE", type(error).__name__, str(error)[:300])


if len(sys.argv) == 4 and sys.argv[1] == "watch" and sys.argv[2].isdigit():
    watch(int(sys.argv[2]), sys.argv[3])
elif len(sys.argv) == 3 and sys.argv[1] in ("run", "page", "run-microphone") and re.fullmatch("[0-9a-f]{40}", sys.argv[2]):
    main(sys.argv[2], sys.argv[1] == "page", sys.argv[1] == "run-microphone")
else:
    raise SystemExit("run, run-microphone or page, and a full commit ID")
