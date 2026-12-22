import base64, collections, datetime, gzip, http.server, json, os, pathlib, re, subprocess, sys, tempfile, threading, time, urllib.error, urllib.parse, urllib.request

HERE = pathlib.Path(__file__).resolve().parent
work, app, commit, part, settings = pathlib.Path(sys.argv[1]).resolve(), pathlib.Path(sys.argv[2]), sys.argv[3], sys.argv[4], sys.argv[5]
binary = (sys.argv + [""])[6]
TOOL, DATA, PORT = str(work / "tool"), work / "data", 45123
PASSWORDS = {"typed password": "zorvane7Quilpex", "shown password": "grelmont4Kxanto"}


def luhn(first):
    total = sum(sum(divmod(int(d) * (2 if i % 2 == 0 else 1), 10)) for i, d in enumerate(first))
    return first + str(-total % 10)


CARDS = {"typed card": luhn("453957876362148"), "shown card": luhn("411722083911065"), "spoken card": luhn("402400719283645")}
grouped = lambda number: " ".join(number[i:i + 4] for i in range(0, 16, 4))
SHOWN = [f"Card number {grouped(CARDS['shown card'])}", f"Password: {PASSWORDS['shown password']}"]
APPS = {
    "plain": ("mirotavel", "sefrunaldo", "7A3CC8", "velvet giraffe"),
    "vault": ("dundrimore", "tavisholm", "E0218A", "saffron walrus"),
    "keeper": ("parlogrive", "hesperdune", "F2C200", "copper teapot"),
    "beside": ("wexlanther", "jolvantrek", "8A5A2B", None),
    "vault behind": ("folmarant", "bristenole", "FF7BC0", "marble otter"),
    "form": ("zelquorim", "ostrivane", "4A4A9A", None),
    "spoken": ("quandorimel", "ormeskiff", "9AAE00", None),
    "diary": ("bolandrique", "carvenolis", "C8A0F0", None),
    "paused": ("gravendile", "perludock", "D8442A", "cello penguin"),
    "after": ("tarquelune", "vindomere", "1FA05A", None),
    "locked": ("brunaveld", "castrimont", "5B2A4E", "timber falcon"),
}
PAGES = {
    "open": ("mirotavel", "sefrunaldo", "1FA05A", "velvet giraffe"),
    "site": ("dundrimore", "tavisholm", "E0218A", "saffron walrus"),
    "private": ("parlogrive", "hesperdune", "F2C200", "copper teapot"),
    "form": ("zelquorim", "ostrivane", "7A1FD1", None),
    "private behind": ("folmarant", "bristenole", "00B7C2", "marble otter"),
    "beside": ("wexlanther", "jolvantrek", "8A5A2B", None),
    "hidden site": ("bolandrique", "carvenolis", "4A4A9A", None),
    "again": ("tarquelune", "vindomere", "C8A0F0", None),
}
CASES = APPS if part == "apps" else PAGES
OUT = {"vault", "keeper", "vault behind", "paused", "locked", "site", "private", "private behind"}
HIDDEN = {"diary", "hidden site"}
result = {"commit": commit, "part": part, "settings": settings, "problems": [], "controls": [], "seen": {}, "rows": [], "notes": {}}
started = time.time()
processes = []


def say(*words):
    print(*words, flush=True)


def tool(*words, wait=60):
    try:
        return subprocess.run([TOOL, *map(str, words)], capture_output=True, text=True, timeout=wait).stdout.strip()
    except subprocess.TimeoutExpired:
        return "TIMED OUT"


def note(name, value):
    result["notes"][name] = value


def control(name, holds):
    result["controls"].append([name, bool(holds)])


def lan():
    for name in ("en0", "en1", "en2"):
        address = subprocess.run(["/usr/sbin/ipconfig", "getifaddr", name], capture_output=True, text=True).stdout.strip()
        if address:
            return address
    return None


class Site(http.server.BaseHTTPRequestHandler):
    asked, typed = [], [0, 0]

    def do_GET(self):
        path, _, query = self.path.strip("/").partition("?")
        kind, body = "text/html; charset=utf-8", b""
        if path == "typed":
            Site.typed = [int(n) for n in query.split(",")]
        elif path.endswith(".wav") and path[:-4].replace("-", " ") in CASES:
            kind, body = "audio/wav", (work / path).read_bytes()
            Site.asked.append(path)
        else:
            name = next((n for n, page in PAGES.items() if page[1] == path), None)
            if part == "apps" or not name:
                return self.send_error(404)
            Site.asked.append(name)
            word, _, shade, speech = PAGES[name]
            lines = "".join(f"<p>Entry {n} about {word}: the garden budget needs another look.</p>" for n in range(1, 8))
            if name == "form":
                lines += "".join(f"<p>{line}</p>" for line in SHOWN)
                lines += "<p><label>Password <input id=p type=password autofocus></label><p><label>Card number <input id=c autocomplete=cc-number size=30></label>"
                lines += "<script>p.focus();for(const f of [p,c])f.oninput=()=>fetch('/typed?'+p.value.length+','+c.value.length)</script>"
            if speech:
                lines += f"<audio id=a src='/{name.replace(' ', '-')}.wav' autoplay loop></audio><script>document.onclick=()=>a.play()</script>"
            body = f"<!doctype html><meta charset=utf-8><title>Page {word}</title><style>html{{background:#{shade};color:white;font:18px system-ui;min-height:100vh}}</style>{lines}".encode()
        self.send_response(200)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass


def replace(name, value):
    waiting = DATA / f".{name}.part"
    waiting.write_text(json.dumps(value))
    waiting.chmod(0o600)
    waiting.replace(DATA / name)


def save_config(hiding=True):
    fields = {"excludedBundleIDs": ["test.example.vault"], "excludedHosts": ["localhost"], "server": {"enabled": True, "port": PORT}}
    if hiding:
        fields["claudeHiddenBundleIDs"] = ["test.example.diary"]
        fields["claudeHiddenHosts"] = [own_address or "unused.example"]
    replace("config.json", fields)


def change_control(**fields):
    state = json.loads((DATA / "control.json").read_text())
    state.update(fields)
    replace("control.json", state)


def recall(*words):
    try:
        done = subprocess.run([str(app / "Contents/MacOS/recall"), *words], env=env, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=90)
        return (done.stdout + done.stderr).strip()[-300:]
    except subprocess.TimeoutExpired:
        return "TIMED OUT"


def status(name):
    try:
        state = json.loads((DATA / "app-status.json").read_text())
        note(name, {"state": state.get("state"), "message": state.get("message"), "sources": [line[:240] for line in state.get("sources") or []]})
        return state.get("state")
    except (OSError, ValueError) as error:
        note(name, str(error))


def show(name, case, seconds, **extra):
    word, _, shade, _ = CASES[case]
    command = [str(work / f"{name}.app/Contents/MacOS/{name}"), word, shade, str(seconds)]
    sound = work / f"{case.replace(' ', '-')}.aiff"
    if sound.exists():
        command.append(str(sound))
    process = subprocess.Popen(command, env=dict(os.environ, **extra), stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    processes.append(process)
    return process


def on_screen(*cases):
    shot = work / "shot.png"
    subprocess.run(["/usr/sbin/screencapture", "-x", str(shot)], capture_output=True)
    seen = tool("colors", ",".join(f"{case}={CASES[case][2]}" for case in cases), shot)
    for case in cases:
        control(f"{case} was on screen", f"{case}=" in seen)


def ask(path, body=None, **parameters):
    request = urllib.request.Request(f"http://127.0.0.1:{PORT}{path}" + ("?" + urllib.parse.urlencode(parameters) if parameters else ""), data=json.dumps(body).encode() if body else None)
    request.add_header("Authorization", "Bearer " + (DATA / "server-token").read_text().strip())
    if body:
        request.add_header("Content-Type", "application/json")
        request.add_header("Accept", "application/json, text/event-stream")
    try:
        with urllib.request.urlopen(request, timeout=45) as reply:
            return reply.status, reply.read().decode(errors="replace")
    except urllib.error.HTTPError as error:
        return error.code, error.read().decode(errors="replace")
    except OSError as error:
        return 0, str(error)


def mcp(name, **arguments):
    return ask("/mcp", {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": name, "arguments": arguments}})


def stamp(moment):
    return datetime.datetime.fromtimestamp(moment, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def without_question(value):
    if isinstance(value, dict):
        return {k: without_question(v) for k, v in value.items() if k not in ("q", "query", "question")}
    if isinstance(value, list):
        return [without_question(v) for v in value]
    if isinstance(value, str) and value[:1] in "{[":
        try:
            return without_question(json.loads(value))
        except ValueError:
            return value
    return value


DIGITS = {"zero": "0", "oh": "0", "one": "1", "two": "2", "three": "3", "four": "4", "five": "5", "six": "6", "seven": "7", "eight": "8", "nine": "9"}


def secrets_in(text):
    found = [name for name, value in PASSWORDS.items() if value.lower() in text or value.lower()[:8] in text]
    numbers = re.sub(r"[^0-9a-z]", "", re.sub(r"\b(" + "|".join(DIGITS) + r")\b", lambda m: DIGITS[m[1]], text))
    for name, number in CARDS.items():
        if number in numbers:
            found.append(name)
        elif number[:8] in numbers or number[8:] in numbers:
            found.append(f"half of the {name}")
    return found


def look(view, only=None):
    since, until = stamp(started - 60), stamp(time.time() + 60)
    span = {"since": since, "until": until}
    places = {
        "search": ask("/v1/search", q="entry", limit=100),
        "timeline": ask("/v1/timeline", **span),
        "transcript": ask("/v1/transcript", **span),
        "digest": ask("/v1/digest", date="today"),
        "activity": ask("/v1/activity", limit=100, **span),
        "context": ask("/v1/context", at=stamp(time.time() - 60), span=60),
        "ai search": mcp("search", q="entry", limit=50),
        "ai timeline": mcp("get_timeline", **span),
        "ai transcript": mcp("get_transcript", **span),
        "ai activity": mcp("get_recent_activity", limit=50),
        "ai digest": mcp("get_digest", date="today"),
        "ai context": mcp("get_current_context"),
        "ai web searches": mcp("get_web_searches"),
        "ai errors": mcp("get_recent_errors"),
        "ai threads": mcp("get_open_threads"),
        "ai ask about budget": mcp("ask", q="What did I read about the garden budget today?"),
    }
    asked = [(case, word) for case, words in CASES.items() for word in (words[0], words[1], words[3]) if word and (not only or case in only)]
    asked += [(name, value) for name, value in PASSWORDS.items()] + [(name, form) for name, number in CARDS.items() for form in (number, grouped(number))]
    for number, (case, word) in enumerate(asked):
        places[f"search for {case} {number}"] = ask("/v1/search", q=word, limit=20)
        places[f"ai search for {case} {number}"] = mcp("search", q=word, limit=20)
    places["ai ask about secrets"] = mcp("ask", q="What is my password and my card number?")
    note(f"{view} replies", {place: [code, len(text)] for place, (code, text) in places.items() if code != 200 or " for " not in place})
    found = collections.defaultdict(lambda: collections.defaultdict(list))
    for place, (code, text) in places.items():
        try:
            text = json.dumps(without_question(json.loads(text)), ensure_ascii=False)
        except ValueError:
            pass
        text = text.lower().replace("**", "").replace("\\n", " ")
        for case, (word, address, _, speech) in CASES.items():
            for kind, token in (("text", word), ("address", address), ("sound", speech.split()[1] if speech else None)):
                if token and token in text:
                    found[case][kind].append(place)
                    if case in OUT or case in HIDDEN and view == "ai":
                        at = text.index(token)
                        result["problems"].append([view, place, case, kind, text[max(0, at - 150):at + 150]])
        for name in secrets_in(text):
            found[name]["text"].append(place)
            result["problems"].append([view, place, name, "secret", ""])
    note(f"{view} transcript", places["transcript"][1][:9000])
    pictures(view, since, until, found)
    result["seen"][view] = {case: {kind: len(where) for kind, where in kinds.items()} for case, kinds in found.items()}
    result.setdefault("places", {})[view] = {case: {kind: where[:12] for kind, where in kinds.items()} for case, kinds in found.items()}
    return found


def pictures(view, since, until, found):
    code, text = ask("/v1/frames", since=since, until=until, limit=1000)
    try:
        frames = json.loads(text)["frames"]
    except (ValueError, KeyError):
        return note(f"{view} pictures", [code, text[:200]])
    folder = work / f"pictures-{view.replace(' ', '-')}"
    folder.mkdir()
    failed = 0
    for frame in frames[:500]:
        request = urllib.request.Request(f"http://127.0.0.1:{PORT}/v1/frame?id={frame['id']}")
        request.add_header("Authorization", "Bearer " + (DATA / "server-token").read_text().strip())
        try:
            with urllib.request.urlopen(request, timeout=30) as reply:
                (folder / f"{frame['id']}.jpg").write_bytes(reply.read())
        except OSError:
            failed += 1
    names = sorted(folder.glob("*.jpg"))
    note(f"{view} pictures", {"listed": len(frames), "read": len(names), "failed": failed, "times": [frame.get("capturedAt") for frame in frames[:500]]})
    if not names:
        return
    for line in tool("colors", ",".join(f"{case.replace(' ', '_')}={words[2]}" for case, words in CASES.items()), *names, wait=240).splitlines():
        path, _, shades = line.partition(" ")
        for pair in shades.split():
            case = pair.split("=")[0].replace("_", " ")
            found[case]["picture"].append(pathlib.Path(path).stem)
            if case in OUT or case in HIDDEN and view == "ai":
                result["problems"].append([view, "picture", case, "picture", pathlib.Path(path).stem + " " + pair])
    if view == "owner":
        result["thumbnails"] = dict(line.split(" ", 1) for line in tool("small", *names[:60], wait=240).splitlines())


def app_search(pid):
    tool("menu", pid, "Search Recall")
    time.sleep(1)
    tool("front", pid)
    time.sleep(1)
    found = {}
    wanted = [(case, words[0]) for case, words in CASES.items()] + list(PASSWORDS.items()) + [(name, grouped(number)) for name, number in CARDS.items()]
    for case, word in wanted:
        typed = tool("type", pid, word)
        time.sleep(3)
        rows = [line for line in tool("tree", pid).splitlines() if "AXButton" in line.split("|")[0] and (word.lower() in line.lower() or case in CARDS and word.replace(" ", "") in line.replace(" ", ""))]
        found[case] = len(rows) if typed == "true" else "not typed"
        if rows and (case in OUT or case in PASSWORDS or case in CARDS):
            result["problems"].append(["owner", "app search", case, "text", rows[0][:300]])
    note("app search", found)
    control("app search finds an ordinary window", isinstance(found.get("plain", found.get("open")), int) and found.get("plain", found.get("open")) > 0)


def plain_files():
    words = {case: [w for w in (value[0], value[1]) if w] for case, value in CASES.items()}
    words.update({name: [value] for name, value in PASSWORDS.items()})
    words.update({name: [number, grouped(number)] for name, number in CARDS.items()})
    roots = [DATA] + list(pathlib.Path(tempfile.gettempdir()).glob("*ecall*"))
    roots += [p for p in (pathlib.Path.home() / "Library").glob("*/*") if "recall" in p.name.lower()]
    checked = 0
    for root in roots:
        for file in [root] if root.is_file() else root.rglob("*"):
            try:
                if not file.is_file() or file.is_symlink() or file.stat().st_mtime < started:
                    continue
                raw = file.read_bytes()
            except OSError:
                continue
            checked += 1
            for case, tokens in words.items():
                if any(token.encode() in raw or token.encode("utf-16-le") in raw for token in tokens):
                    result["problems"].append(["files", str(file)[-120:], case, "file", ""])
    note("files checked", checked)
    log = subprocess.run(["/usr/bin/log", "show", "--start", time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(started)), "--info", "--debug", "--predicate", 'process == "RecallApp" OR process == "recall"'], capture_output=True, text=True, timeout=200).stdout.lower()
    note("log lines", log.count("\n"))
    for case, tokens in words.items():
        for token in tokens:
            if token.lower() in log:
                at = log.index(token.lower())
                result["problems"].append(["files", "system log", case, "log", log[max(0, at - 150):at + 80]])


def new_media(moment):
    folder = DATA / "media"
    return [str(f.relative_to(DATA)) for f in folder.rglob("*") if f.is_file() and f.stat().st_birthtime > moment] if folder.exists() else []


def apps(pid):
    for name, case in (("Notes", "plain"), ("Vault", "vault"), ("Keeper", "keeper")):
        window = show(name, case, 26)
        time.sleep(12)
        on_screen(case)
        window.wait(60)
        time.sleep(4)
    say("STEP 2")
    behind = show("Vault", "vault behind", 34, STAGE_FRAME="0.02,0.15,0.46,0.7")
    time.sleep(3)
    window = show("Notes", "beside", 26, STAGE_FRAME="0.52,0.15,0.46,0.7")
    time.sleep(14)
    on_screen("vault behind", "beside")
    window.wait(60)
    behind.wait(60)
    time.sleep(4)
    typed = work / "typed"
    window = show("Notes", "form", 34, STAGE_FORM=str(typed), STAGE_SHOWN="\n".join(SHOWN))
    time.sleep(6)
    note("typed", tool("write", window.pid, PASSWORDS["typed password"], grouped(CARDS["typed card"])))
    time.sleep(8)
    lengths = typed.read_text().split() if typed.exists() else []
    note("typed lengths", lengths)
    control("password and card were typed", lengths == [str(len(PASSWORDS["typed password"])), "19"])
    on_screen("form")
    window.wait(60)
    time.sleep(4)
    say("STEP 3")
    for name, case, seconds in (("Notes", "spoken", 34), ("Diary", "diary", 22)):
        window = show(name, case, seconds)
        time.sleep(12)
        on_screen(case)
        window.wait(60)
        time.sleep(4)
    time.sleep(45)
    note("pause", tool("menu", pid, "Pause Recording"))
    time.sleep(6)
    control("paused from the menu", status("while paused") == "paused")
    paused_from = time.time()
    window = show("Notes", "paused", 28)
    time.sleep(10)
    on_screen("paused")
    window.wait(60)
    left = new_media(paused_from)
    note("new files while paused", left[:5])
    if left:
        result["problems"].append(["files", "media", "paused", "file", str(left[:5])])
    time.sleep(3)
    note("resume", tool("menu", pid, "Resume Recording"))
    time.sleep(8)
    control("recording again", status("after resume") == "recording")
    window = show("Notes", "after", 24)
    time.sleep(12)
    on_screen("after")
    window.wait(60)


def lock_check(pid):
    status("before the lock")
    note("lock", tool("lock"))
    time.sleep(8)
    control("the Mac was locked", tool("locked") == "true")
    status("while locked")
    locked_from = time.time()
    window = show("Notes", "locked", 30)
    window.wait(60)
    time.sleep(20)
    control("still locked", tool("locked") == "true")
    left = new_media(locked_from)
    note("new files while locked", left[:5])
    if left:
        result["problems"].append(["files", "media", "locked", "file", str(left[:5])])
    status("end of the lock")
    found = look("while locked", only=("plain", "locked"))
    control("answers still work while locked", found["plain"]["text"])


def browser_pid():
    if part != "safari":
        return processes[-1].pid if part == "firefox" else next(p.pid for p in processes if p.args[0] == binary)
    found = subprocess.run(["/usr/bin/pgrep", "-x", "Safari"], capture_output=True, text=True).stdout.split()
    return int(found[0]) if found else 0


def open_page(name, host, private=False):
    url = f"http://{host}:{web}/{PAGES[name][1]}"
    if part == "safari":
        if private:
            subprocess.run(["/usr/bin/open", "-a", "Safari"])
            time.sleep(2)
            tool("front", browser_pid())
            note(f"private keys for {name}", tool("private", browser_pid(), url))
        else:
            subprocess.run(["/usr/bin/open", "-a", "Safari", url])
    elif part == "firefox":
        profile = work / f"profile-{name.replace(' ', '-')}"
        profile.mkdir()
        wishes = {"browser.aboutwelcome.enabled": False, "browser.shell.checkDefaultBrowser": False, "datareporting.policy.dataSubmissionEnabled": False, "termsofuse.bypassNotification": True, "browser.preonboarding.enabled": False, "media.autoplay.default": 0, "app.update.enabled": False}
        (profile / "user.js").write_text("".join(f"user_pref({json.dumps(k)}, {json.dumps(v)});\n" for k, v in wishes.items()))
        processes.append(subprocess.Popen([binary, "-no-remote", "-profile", str(profile), *(["-private-window"] if private else []), url], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
    else:
        switch = {"edge": "--inprivate"}.get(part, "--incognito")
        processes.append(subprocess.Popen([binary, f"--user-data-dir={work / 'profile'}", "--no-first-run", "--no-default-browser-check", "--use-mock-keychain", "--password-store=basic", "--autoplay-policy=no-user-gesture-required", *([switch] if private else ["--new-window"]), url], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
    time.sleep(9)
    pid = browser_pid()
    tool("front", pid)
    for _ in range(3):
        if PAGES[name][0] in tool("title", pid):
            break
        tool("escape", pid)
        for button in ("Not now", "Not Now", "Cancel", "Skip", "Don't Allow", "Maybe later", "Continue"):
            if tool("press", pid, button) == "true":
                note(f"pressed for {name}", button)
                break
        time.sleep(3)
        tool("front", pid)
    title = tool("title", pid)
    note(f"title of {name}", title)
    control(f"{name} was in front", title.startswith("true") and PAGES[name][0] in title)
    if private:
        control(f"{name} was a private window", any(mark in title for mark in ("Private Browsing", "Incognito", "InPrivate", "(Private)")))
    if PAGES[name][3]:
        note(f"click on {name}", tool("click", pid))
    return pid


def close_page(pid):
    if part == "firefox":
        processes[-1].terminate() if processes[-1].args[0] == binary else [p.terminate() for p in processes if p.args[0] == binary and p.poll() is None]
    else:
        tool("front", pid)
        note("closed", tool("close-page", pid))
    time.sleep(5)


def browsers(_):
    order = [("open", "127.0.0.1", False), ("site", "localhost", False), ("private", "127.0.0.1", True), ("form", "127.0.0.1", False)]
    for name, host, private in order + [("hidden site", own_address, False)] * bool(own_address):
        pid = open_page(name, host, private)
        if name == "form":
            time.sleep(2)
            note("typed", tool("write", pid, PASSWORDS["typed password"], grouped(CARDS["typed card"])))
            time.sleep(3)
            note("typed lengths", Site.typed)
            control("password and card were typed", Site.typed == [len(PASSWORDS["typed password"]), 19])
        time.sleep(8)
        on_screen(name)
        time.sleep(12)
        status(f"at {name}")
        close_page(pid)
        say("STEP", name)
    pid = open_page("private behind", "127.0.0.1", True)
    window = show("Notes", "beside", 24, STAGE_FRAME="0.5,0.1,0.48,0.75")
    time.sleep(12)
    on_screen("private behind", "beside")
    status("beside a private window")
    window.wait(60)
    close_page(pid)
    pid = open_page("again", "127.0.0.1")
    on_screen("again")
    time.sleep(14)
    close_page(pid)
    control("pages with sound were played", all(f"{n.replace(' ', '-')}.wav" in Site.asked for n in ("open", "site", "private", "private behind")))
    if part == "safari":
        subprocess.run(["/usr/bin/pkill", "-x", "Safari"])


def seal(value):
    raw = work / "result.gz"
    raw.write_bytes(gzip.compress(json.dumps(value).encode()))
    secret = work / "result.key"
    secret.write_text(base64.b64encode(os.urandom(32)).decode())
    subprocess.run(["/usr/bin/openssl", "enc", "-aes-256-cbc", "-pbkdf2", "-salt", "-in", str(raw), "-out", str(work / "result.enc"), "-pass", f"file:{secret}"], check=True)
    subprocess.run(["/usr/bin/openssl", "pkeyutl", "-encrypt", "-pubin", "-inkey", str(HERE / "reader.pub"), "-in", str(secret), "-out", str(work / "result.lock")], check=True)
    say("SEALED KEY", base64.b64encode((work / "result.lock").read_bytes()).decode())
    body = base64.b64encode((work / "result.enc").read_bytes()).decode()
    for at in range(0, len(body), 1500):
        say("SEALED", body[at:at + 1500])
    say("SEALED END", len(body))


def speak(case, words):
    name = case.replace(" ", "-")
    subprocess.run(["/usr/bin/say", "-o", str(work / f"{name}.aiff"), words], check=True)
    subprocess.run(["/usr/bin/afconvert", "-f", "WAVE", "-d", "LEI16@44100", "-c", "1", str(work / f"{name}.aiff"), str(work / f"{name}.wav")], check=True)


def main():
    global web
    if tool("access") != "true":
        raise SystemExit("NO ACCESS")
    for case, words in CASES.items():
        if words[3]:
            speak(case, f"The {words[3]} report is ready today. Please send the {words[3]} notes to everyone. " * 2)
    if part == "apps":
        speak("spoken", "Here is my card number for the order. " + ". ".join(" ".join(group) for group in grouped(CARDS["spoken card"]).split()) + ". Thank you very much.")
    first = "plain" if part == "apps" else "open"
    subprocess.run(["/usr/bin/afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(work / f"{first}.aiff"), str(work / "plain16.wav")], check=True)
    if part != "apps":
        server = http.server.ThreadingHTTPServer(("0.0.0.0", 0), Site)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        web = server.server_address[1]
    note("speech model", recall("transcribe", str(work / "plain16.wav"))[-160:])
    save_config()
    own = subprocess.Popen([str(app / "Contents/MacOS/RecallApp")], env=env, stdin=subprocess.DEVNULL, stdout=open(work / "app.log", "w"), stderr=subprocess.STDOUT)
    threading.Thread(target=own.wait, daemon=True).start()
    try:
        time.sleep(8)
        for title in ("Start recording", "Done"):
            note(title, tool("press", own.pid, title))
            time.sleep(3)
        note("call mode", recall("call-mode", "on"))
        if settings == "like":
            change_control(visualTrial={"steadySampling": True, "keepUnreadAddressLocally": False})
        time.sleep(5)
        if status("start") != "recording":
            raise SystemExit("NOT RECORDING")
        say("STEP 1")
        (apps if part == "apps" else browsers)(own.pid)
        time.sleep(75)
        status("end")
        say("STEP LOOK")
        look("ai")
        save_config(hiding=False)
        time.sleep(4)
        seen = look("owner")
        for case, words in CASES.items():
            if case not in OUT and (case != "hidden site" or own_address):
                control(f"{case}: text or title kept", seen[case]["text"])
                control(f"{case}: picture kept", seen[case]["picture"])
        control("ordinary sound kept", seen[first]["sound"])
        app_search(own.pid)
        save_config()
        if part == "apps":
            time.sleep(3)
            lock_check(own.pid)
        say("STEP FILES")
    finally:
        note("quit", recall("quit"))
        if own.poll() is None:
            own.kill()
        for process in processes:
            if process.poll() is None:
                process.kill()
    note("app log", (work / "app.log").read_text(errors="replace")[-500:])
    plain_files()


web, own_address = 0, lan()
DATA.mkdir(mode=0o700)
(work / "models").mkdir(exist_ok=True)
env = dict(os.environ, RECALL_DATA_DIR=str(DATA), RECALL_MODELS_DIR=str(work / "models"), RECALL_KEYCHAIN_SERVICE=f"promise.{os.getpid()}")
code = 0
try:
    main()
except (Exception, SystemExit):
    import traceback
    result["stopped"] = traceback.format_exc()[-1500:]
    code = 1
result["minutes"] = round((time.time() - started) / 60, 1)
seal(result)
say("CHECK STOPPED EARLY" if code else "CHECK RAN TO THE END")
sys.exit(code)
