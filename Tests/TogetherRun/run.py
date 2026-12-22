import base64, collections, datetime, gzip, http.server, json, os, pathlib, socket, subprocess, sys, tempfile, threading, time, urllib.error, urllib.parse, urllib.request

HERE = pathlib.Path(__file__).resolve().parent
work, app, commit = pathlib.Path(sys.argv[1]).resolve(), pathlib.Path(sys.argv[2]), sys.argv[3]
TOOL, DATA, PORT = str(work / "tool"), work / "data", 45123
CASES = {
    "deleted": ("mirotavel", "F2C200", "canyon lobster"),
    "plain": ("bolandrique", "7A3CC8", "velvet giraffe"),
    "app": ("sefrunaldo", "E0218A", "saffron walrus"),
    "before": ("dundrimore", "4A4A9A", "copper teapot"),
    "paused": ("quandorimel", "D8442A", "cello penguin"),
    "timed": ("tavisholm", "C8A0F0", None),
    "after": ("parlogrive", "1FA05A", None),
    "web": ("hesperdune", "8A5A2B", None),
    "site": ("jolvantrek", "FF7BC0", None),
    "unshared": ("ormeskiff", "9AAE00", None),
    "window": ("wexlanther", "5B2A4E", None),
}
EXPECTED = {
    "ai": {"deleted": False, "plain": True, "app": False, "paused": False, "timed": False, "after": True, "web": True, "site": False, "unshared": False, "window": False},
    "owner": {"deleted": False, "plain": True, "app": False, "paused": False, "timed": True, "after": True, "web": True, "site": False, "unshared": True, "window": False},
}
result = {"commit": commit, "problems": [], "controls": [], "seen": {}, "notes": {}}
started = time.time()


def say(*parts):
    print(*parts, flush=True)


def tool(*parts, wait=60):
    done = subprocess.run([TOOL, *map(str, parts)], capture_output=True, text=True, timeout=wait)
    return done.stdout.strip()


def note(name, value):
    result["notes"][name] = value


def problem(view, place, case, detail=""):
    result["problems"].append([view, place, case, str(detail)[:300]])


def lan():
    for name in ("en0", "en1", "en2"):
        address = subprocess.run(["/usr/sbin/ipconfig", "getifaddr", name], capture_output=True, text=True).stdout.strip()
        if address:
            return address
    return None


class Site(http.server.BaseHTTPRequestHandler):
    asked = []

    def do_GET(self):
        name = self.path.strip("/").split("?")[0]
        Site.asked.append((name, self.headers.get("Host")))
        if name not in CASES:
            self.send_response(404)
            self.end_headers()
            return
        token, shade, _ = CASES[name]
        lines = "".join(f"<p>Entry {n} about {token}: the garden budget needs another look.</p>" for n in range(1, 7))
        page = f"<!doctype html><meta charset=utf-8><title>Page {token}</title><style>html{{background:#{shade};color:white;font:18px system-ui}}</style>{lines}<div style='height:900px'></div>".encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(page)))
        self.end_headers()
        self.wfile.write(page)

    def log_message(self, *parts):
        pass


def save_config(shared_all=False, intervals=(), site=None, unshared=None):
    fields = {"excludedBundleIDs": ["test.example.vault"], "excludedHosts": [site], "server": {"enabled": True, "port": PORT}}
    if not shared_all:
        fields["claudeHiddenHosts"] = [unshared]
        fields["aiHiddenIntervals"] = [{"bundleID": "test.example.diary", "start": a - 978307200, "end": b - 978307200} for a, b in intervals]
    part = DATA / ".config.part"
    part.write_text(json.dumps(fields))
    part.chmod(0o600)
    part.replace(DATA / "config.json")


def change_control(**fields):
    file = DATA / "control.json"
    state = json.loads(file.read_text())
    state.update(fields)
    part = DATA / ".control.part"
    part.write_text(json.dumps(state))
    part.chmod(0o600)
    part.replace(file)


def recall(*parts, env):
    try:
        done = subprocess.run([str(app / "Contents/MacOS/recall"), *parts], env=env, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=60)
        return (done.stdout + done.stderr).strip()[-300:]
    except subprocess.TimeoutExpired:
        return "TIMED OUT"


def show(name, case, seconds, speaks=False):
    token, shade, _ = CASES[case]
    command = [str(work / f"{name}.app/Contents/MacOS/{name}"), token, shade, str(seconds)]
    if speaks:
        command.append(str(work / f"{case}.aiff"))
    return subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def on_screen(case):
    shot = work / "shot.png"
    subprocess.run(["/usr/sbin/screencapture", "-x", str(shot)], capture_output=True)
    visible = f"{case}=" in tool("colors", f"{case}={CASES[case][1]}", shot)
    result["controls"].append([f"{case} was on screen", visible])


def ask(path, body=None, **parameters):
    url = f"http://127.0.0.1:{PORT}{path}" + ("?" + urllib.parse.urlencode(parameters) if parameters else "")
    request = urllib.request.Request(url, data=json.dumps(body).encode() if body else None)
    request.add_header("Authorization", "Bearer " + (DATA / "server-token").read_text().strip())
    if body:
        request.add_header("Content-Type", "application/json")
        request.add_header("Accept", "application/json, text/event-stream")
    try:
        with urllib.request.urlopen(request, timeout=30) as reply:
            return reply.status, reply.read()
    except urllib.error.HTTPError as error:
        return error.code, error.read()
    except OSError as error:
        return 0, str(error).encode()


def stamp(moment):
    return datetime.datetime.fromtimestamp(moment, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def mcp(name, **arguments):
    code, reply = ask("/mcp", {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": name, "arguments": arguments}})
    return code, reply


def without_question(value):
    if isinstance(value, dict):
        return {k: without_question(v) for k, v in value.items() if k not in ("q", "query")}
    if isinstance(value, list):
        return [without_question(v) for v in value]
    return value


def look(view):
    since, until = stamp(started - 60), stamp(time.time() + 60)
    places = {
        "search": ask("/v1/search", q="entry", limit=100),
        "timeline": ask("/v1/timeline", since=since, until=until),
        "transcript": ask("/v1/transcript", since=since, until=until),
        "digest": ask("/v1/digest"),
        "activity": ask("/v1/activity", since=since, until=until, limit=100),
        "context": ask("/v1/context", at=stamp(time.time() - 60), span=60),
        "searches": ask("/v1/searches"),
        "ai search": mcp("search", q="entry", limit=50),
        "ai timeline": mcp("get_timeline", since=since, until=until),
        "ai transcript": mcp("get_transcript", since=since, until=until),
        "ai activity": mcp("get_recent_activity", limit=50),
        "ai digest": mcp("get_digest", since=since, until=until),
        "ai context": mcp("get_current_context"),
    }
    for case, (token, _, _) in CASES.items():
        places[f"search for {case}"] = ask("/v1/search", q=token, limit=20)
    note(f"{view} replies", {place: [code, len(text)] for place, (code, text) in places.items()})
    found = collections.defaultdict(list)
    for place, (code, raw) in places.items():
        text = raw.decode(errors="replace")
        if place.startswith("search"):
            try:
                text = json.dumps(without_question(json.loads(text)))
            except ValueError:
                pass
        text = text.lower()
        for case, (token, _, speech) in CASES.items():
            if token in text:
                found[case].append(place)
                if not EXPECTED[view].get(case, True):
                    at = text.index(token)
                    problem(view, place, case, text[max(0, at - 120):at + 120])
            if speech and speech.split()[1] in text:
                found[case + " spoken"].append(place)
                if not EXPECTED[view].get(case, True):
                    problem(view, place, case + " spoken")
    pictures(view, since, until, found)
    result["seen"][view] = found
    for case, wanted in EXPECTED[view].items():
        if wanted:
            result["controls"].append([f"{view} finds {case}", bool(found[case])])
    result["controls"].append([f"{view} hears plain", bool(found["plain spoken"])])


def pictures(view, since, until, found):
    code, raw = ask("/v1/frames", since=since, until=until, limit=1000)
    try:
        frames = json.loads(raw)["frames"]
    except (ValueError, KeyError):
        return note(f"{view} pictures", f"{code} {raw[:200]!r}")
    folder = work / f"pictures-{view}"
    folder.mkdir()
    failed = 0
    for frame in frames[:400]:
        code, image = ask("/v1/frame", id=frame["id"])
        if code == 200:
            (folder / f"{frame['id']}.jpg").write_bytes(image)
        else:
            failed += 1
    names = sorted(folder.glob("*.jpg"))
    note(f"{view} pictures", {"listed": len(frames), "read": len(names), "failed": failed})
    if not names:
        return
    wanted = ",".join(f"{case}={shade}" for case, (_, shade, _) in CASES.items())
    counts = collections.Counter()
    for line in tool("colors", wanted, *names, wait=180).splitlines():
        path, _, shades = line.partition(" ")
        for pair in shades.split():
            case = pair.split("=")[0]
            counts[case] += 1
            if case not in EXPECTED[view]:
                continue
            if counts[case] == 1:
                found[case].append("picture")
            if not EXPECTED[view][case] and counts[case] <= 3:
                problem(view, "picture", case, pathlib.Path(path).name + " " + pair)
    note(f"{view} picture counts", counts)
    if view == "owner":
        result["thumbnails"] = dict(line.split(" ", 1) for line in tool("small", *names[:40], wait=180).splitlines())
        result["times"] = {str(frame["id"]): frame.get("capturedAt") for frame in frames[:40]}
        for case, wanted in EXPECTED[view].items():
            if wanted:
                result["controls"].append([f"{view} sees a picture of {case}", counts[case] > 0])


def app_search(pid, only=None):
    note("open search menu", tool("menu", pid, "Search Recall"))
    time.sleep(1)
    note("search in front", tool("front", pid))
    time.sleep(1)
    found = {}
    for case in only or CASES:
        typed = tool("type", pid, CASES[case][0])
        time.sleep(3)
        rows = [line for line in tool("tree", pid).splitlines() if "AXButton" in line.split("|")[0] and CASES[case][0] in line.lower()]
        found[case] = len(rows) if typed == "true" else "not typed"
        if not only and rows and not EXPECTED["owner"].get(case, True):
            problem("owner", "app search", case, rows[0])
    return found


def media_before(moment):
    folder = DATA / "media"
    return [str(f.relative_to(DATA)) for f in folder.rglob("*") if f.is_file() and f.stat().st_birthtime < moment] if folder.exists() else []


def plain_files(pid):
    tokens = {case: token for case, (token, _, _) in CASES.items()}
    library = pathlib.Path.home() / "Library"
    roots = [DATA] + [p for p in pathlib.Path(tempfile.gettempdir()).glob("*ecall*")]
    roots += [p for p in library.glob("*/*") if "recall" in p.name.lower()]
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
            for case, token in tokens.items():
                if token.encode() in raw or token.encode("utf-16-le") in raw:
                    problem("files", str(file)[-120:], case)
    note("files checked", checked)
    log = subprocess.run(["/usr/bin/log", "show", "--start", time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(started)), "--info", "--debug", "--predicate", 'process == "RecallApp" OR process == "recall"'], capture_output=True, text=True, timeout=150).stdout
    note("log lines", log.count("\n"))
    for case, token in tokens.items():
        if token in log.lower():
            at = log.lower().index(token)
            problem("files", "system log", case, log[max(0, at - 150):at + 80])


def status(name):
    try:
        state = json.loads((DATA / "app-status.json").read_text())
        note(name, {"state": state.get("state"), "message": state.get("message"), "sources": [line[:240] for line in state.get("sources") or []]})
        return state.get("state")
    except (OSError, ValueError) as error:
        note(name, str(error))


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


def main():
    if tool("access") != "True" and tool("access") != "true":
        raise SystemExit("NO ACCESS")
    DATA.mkdir(mode=0o700)
    (work / "models").mkdir(exist_ok=True)
    shared, blocked, unshared = "127.0.0.1", "localhost", lan()
    note("addresses", bool(unshared))
    server = http.server.ThreadingHTTPServer(("0.0.0.0", 0), Site)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    web = server.server_address[1]
    env = dict(os.environ, RECALL_DATA_DIR=str(DATA), RECALL_MODELS_DIR=str(work / "models"), RECALL_KEYCHAIN_SERVICE=f"together.{os.getpid()}")
    note("speech model", recall("transcribe", str(work / "plain.wav"), env=env)[-120:])
    save_config(site=blocked, unshared=unshared or "unused.example")
    process = subprocess.Popen([str(app / "Contents/MacOS/RecallApp")], env=env, stdin=subprocess.DEVNULL, stdout=open(work / "app.log", "w"), stderr=subprocess.STDOUT)
    threading.Thread(target=process.wait, daemon=True).start()
    pid = process.pid
    try:
        time.sleep(8)
        for title in ("Start recording", "Done"):
            note(title, tool("press", pid, title))
            time.sleep(3)
        note("call mode", recall("call-mode", "on", env=env))
        change_control(ownWindows="always")
        time.sleep(4)
        if status("start") != "recording":
            raise SystemExit("NOT RECORDING")
        say("STEP 1")
        first = show("Notes", "deleted", 45, speaks=True)
        time.sleep(8)
        on_screen("deleted")
        time.sleep(10)
        note("own search before delete", app_search(pid, ["deleted"]))
        time.sleep(8)
        tool("press", pid, "Close")
        first.wait(60)
        status("before delete")
        note("delete menu", tool("menu", pid, "Delete Recent", "Last 5 Minutes"))
        time.sleep(1.5)
        note("delete confirmed", tool("press", pid, "Delete"))
        for _ in range(20):
            time.sleep(1)
            text = [line for line in tool("tree", pid).splitlines() if "elet" in line]
            if tool("press", pid, "OK") == "true":
                note("delete answer", text[:6])
                break
        deleted_at = time.time()
        time.sleep(6)
        left = media_before(deleted_at - 1)
        if left:
            problem("files", "media after delete", "deleted", left[:5])
        code, reply = ask("/v1/search", q=CASES["deleted"][0])
        note("search after delete", [code, reply.decode(errors="replace")[:300]])
        result["controls"].append(["delete was confirmed", "delete answer" in result["notes"]])
        say("STEP 2")
        for name, case in (("Notes", "plain"), ("Vault", "app")):
            window = show(name, case, 28, speaks=True)
            time.sleep(12)
            on_screen(case)
            window.wait(60)
            time.sleep(4)
        say("STEP 3")
        window = show("Notes", "before", 22, speaks=True)
        time.sleep(12)
        note("pause", recall("pause", env=env))
        time.sleep(1.5)
        window = show("Notes", "paused", 25, speaks=True)
        time.sleep(8)
        on_screen("paused")
        status("while paused")
        window.wait(60)
        time.sleep(1)
        note("resume", recall("resume", env=env))
        time.sleep(6)
        say("STEP 4")
        begin = time.time()
        intervals = [(begin - 1, begin + 45)]
        save_config(intervals=intervals, site=blocked, unshared=unshared or "unused.example")
        time.sleep(3)
        window = show("Diary", "timed", 28)
        time.sleep(10)
        on_screen("timed")
        window.wait(60)
        time.sleep(max(0, begin + 50 - time.time()))
        window = show("Diary", "after", 25)
        time.sleep(10)
        on_screen("after")
        window.wait(60)
        say("STEP 5")
        note("own search", app_search(pid, ["timed"]))
        time.sleep(8)
        note("own search again", app_search(pid, ["plain"]))
        time.sleep(6)
        status("own windows")
        note("own windows on screen", tool("windows", pid))
        time.sleep(6)
        tool("press", pid, "Close")
        say("STEP 6")
        note("Safari from", stamp(time.time()))
        visits = [("site", blocked)] + ([("unshared", unshared)] if unshared else []) + [("web", shared)]
        for case, host in visits:
            subprocess.run(["/usr/bin/open", "-a", "Safari", f"http://{host}:{web}/{case}"])
            time.sleep(13)
            on_screen(case)
            time.sleep(8)
            status(f"at {case}")
            subprocess.run(["/usr/bin/open", "-a", "Safari"])
            time.sleep(1)
            tool("close-page")
            time.sleep(4)
        tool("private", f"http://{shared}:{web}/window", wait=30)
        time.sleep(9)
        on_screen("window")
        time.sleep(10)
        note("pages opened", [name for name, _ in Site.asked if name in CASES])
        subprocess.run(["/usr/bin/pkill", "-x", "Safari"])
        time.sleep(5)
        note("last pause", recall("pause", env=env))
        time.sleep(35)
        status("end")
        say("STEP 7")
        look("ai")
        save_config(shared_all=True, site=blocked)
        time.sleep(3)
        look("owner")
        found = app_search(pid)
        result["seen"]["app search"] = found
        result["controls"].append(["app search finds plain", bool(found.get("plain")) and found["plain"] != "not typed"])
        own = ask("/v1/search", q=CASES["timed"][0], app="Recall", limit=20)
        copies = lambda reply: len(json.loads(reply[1]).get("results", [])) if reply[0] == 200 else reply[0]
        note("own copies of timed", copies(own))
        if copies(own):
            problem("owner", "own window copy", "timed")
        shown = copies(ask("/v1/search", q=CASES["plain"][0], app="Recall", limit=20))
        result["controls"].append(["a copy of Recall's own window was recorded", bool(shown)])
    finally:
        note("quit", recall("quit", env=env))
        if process.poll() is None:
            process.kill()
    note("app log", (work / "app.log").read_text(errors="replace")[-500:])
    say("STEP 8")
    plain_files(pid)


code = 0
try:
    main()
except (Exception, SystemExit) as error:
    import traceback
    result["stopped"] = traceback.format_exc()[-1500:]
    code = 1
result["minutes"] = round((time.time() - started) / 60, 1)
seal(result)
say("CHECK STOPPED EARLY" if code else "CHECK RAN TO THE END")
sys.exit(code)
