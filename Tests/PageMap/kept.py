import base64, collections, datetime, gzip, http.server, json, os, pathlib, subprocess, sys, threading, time, urllib.error, urllib.parse, urllib.request

work, app, browser, binary, commit = pathlib.Path(sys.argv[1]).resolve(), pathlib.Path(sys.argv[2]), sys.argv[3], sys.argv[4], sys.argv[5]
SAME, SILENT = sys.argv[6:] in (["same"], ["silent"]), sys.argv[6:] in (["silent"], ["long"])
LONG = sys.argv[6:] == ["long"]
running = []
HERE = pathlib.Path(__file__).resolve().parent
DATA, PORT = work / "data", 45123
PAGES = {
    "open": {"title": "mirotavel", "address": "sefrunaldo", "text": "bolandrique", "color": "1FA05A", "sound": "velvet giraffe"},
    "site": {"title": "dundrimore", "address": "tavisholm", "text": "quandorimel", "color": "E0218A", "sound": "saffron walrus"},
    "private": {"title": "parlogrive", "address": "hesperdune", "text": "ormeskiff", "color": "F2C200", "sound": "copper teapot"},
    "again": {"title": "wexlanther", "address": "jolvantrek", "text": "carvenolis", "color": "8A5A2B", "sound": "cello penguin"},
    "turn": {"title": "folmarant", "address": "bristenole", "text": "gravendile", "color": "00B7C2", "sound": "marble otter", "next": "turnsite"},
    "turnsite": {"title": "zelquorim", "address": "ostrivane", "text": "perludock", "color": "7A1FD1", "sound": "timber falcon", "next": "turn"},
}
SWITCH = {"edge": "--inprivate", "brave": "--incognito", "vivaldi": "--incognito", "opera": "--private", "chrome": "--incognito"}[browser]
result = {"browser": browser, "commit": commit, "windows": {}, "saved": {}, "rows": [], "notes": {}, "titles": []}
watching = [True]
started = time.time()


class Site(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        path = self.path.strip("/").split("?")[0]
        kind = "text/html; charset=utf-8"
        if path.endswith(".wav") and path[:-4] in PAGES:
            body, kind = (work / path).read_bytes(), "audio/wav"
        else:
            name = next((n for n, page in PAGES.items() if page["address"] == path), None)
            if not name:
                return self.send_error(404)
            page = PAGES[name]
            lines = "".join(f"<p>Entry {n} about {page['text']}: the garden budget needs another look.</p>" for n in range(1, 9))
            if "next" in page:
                host = "localhost" if page["next"] == "turnsite" else "127.0.0.1"
                lines += f"<script>setTimeout(()=>location.href='http://{host}:{web}/{PAGES[page['next']]['address']}',{1700 if LONG else 4000})</script>"
            sound = "" if SILENT else f"<audio src=/{name}.wav autoplay loop></audio>"
            body = f"<!doctype html><meta charset=utf-8><title>Page {page['title']}</title><style>html{{background:#{page['color']};color:white;font:18px system-ui}}</style>{lines}{sound}".encode()
        self.send_response(200)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass


def say(*words):
    print(*words, flush=True)


def tool(name, pid, *words):
    try:
        return subprocess.run([str(work / "tool"), name, str(pid), *map(str, words)], capture_output=True, text=True, timeout=120).stdout.strip()
    except subprocess.TimeoutExpired:
        return ""


def recall(*words):
    try:
        done = subprocess.run([str(app / "Contents/MacOS/recall"), *words], env=env, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=90)
        return (done.stdout + done.stderr).strip()[-300:]
    except subprocess.TimeoutExpired:
        return "TIMED OUT"


def ask(path, **parameters):
    request = urllib.request.Request(f"http://127.0.0.1:{PORT}{path}?" + urllib.parse.urlencode(parameters))
    request.add_header("Authorization", "Bearer " + (DATA / "server-token").read_text().strip())
    try:
        with urllib.request.urlopen(request, timeout=30) as reply:
            return reply.status, reply.read()
    except urllib.error.HTTPError as error:
        return error.code, error.read()
    except OSError as error:
        return 0, str(error).encode()


def stamp(moment):
    return datetime.datetime.fromtimestamp(moment, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def rows(value):
    if isinstance(value, dict):
        if any(isinstance(v, str) for v in value.values()):
            yield {k: v for k, v in value.items() if isinstance(v, (str, int, float)) and k not in ("q", "query")}
        for item in value.values():
            yield from rows(item)
    elif isinstance(value, list):
        for item in value:
            yield from rows(item)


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


def status(name):
    try:
        state = json.loads((DATA / "app-status.json").read_text())
        result["notes"][name] = [state.get("state"), [line[:260] for line in state.get("sources") or []]]
    except (OSError, ValueError) as error:
        result["notes"][name] = str(error)


def watch():
    last = None
    while watching:
        if running:
            seen = tool("titles", running[0].pid)
            if seen != last:
                last = seen
                result["titles"].append([stamp(time.time()), json.loads(seen or "{}")])
        time.sleep(2)


def visit(name, host, *switches):
    page = PAGES[name]
    began = time.time()
    process = subprocess.Popen([binary, f"--user-data-dir={work / ('profile-' + ('same' if SAME else name))}", "--no-first-run", "--no-default-browser-check", "--use-mock-keychain", "--password-store=basic", "--autoplay-policy=no-user-gesture-required", *switches, f"http://{host}:{web}/{page['address']}"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if SAME:
        running.append(process)
        process = running[0]
    else:
        running[:] = [process]
    time.sleep(6)
    tool("front", process.pid)
    time.sleep(6)
    for attempt in range(3):
        looked = json.loads(tool("map", process.pid) or "{}")
        if (looked.get("window") or {}).get("title"):
            break
        words = [[x["r"], x.get("t"), x.get("d"), x.get("v")] for x in looked.get("tree", {}).get("outside", []) if any(x.get(k) for k in "tdv")]
        result["notes"][f"in front of {name} {attempt}"] = [looked.get("window"), looked.get("windows"), words[:40]]
        tool("key", process.pid, 53)
        time.sleep(1)
        if attempt == 1:
            for button in ("Not now", "Cancel", "Close", "Skip", "Don't Allow", "Maybe later"):
                if tool("press", process.pid, button) == "true":
                    result["notes"][f"pressed for {name}"] = button
                    break
        time.sleep(2)
    time.sleep(8)
    looked = json.loads(tool("map", process.pid) or "{}")
    shot = work / f"{name}.png"
    subprocess.run(["/usr/sbin/screencapture", "-x", str(shot)], capture_output=True)
    window = looked.get("window") or {}
    result["windows"][name] = {"front": looked.get("front"), "title": window.get("title"), "document": window.get("document"), "pages": [a.get("url") for a in looked.get("tree", {}).get("areas", [])], "fields": [x for x in looked.get("tree", {}).get("outside", []) if x["r"] == "AXTextField"], "color": tool("colors", process.pid, f"{name}={page['color']}", shot).split(" ", 1)[1:], "from": stamp(began)}
    time.sleep(600 if LONG and name == "turn" else 40 if name == "turn" else 20)
    status(f"at {name}")
    if SAME and name != "turn":
        result["notes"][f"closed {name}"] = [tool("front", process.pid), tool("key", process.pid, 13, "c")]
    else:
        process.terminate()
        try:
            process.wait(15)
        except subprocess.TimeoutExpired:
            process.kill()
    result["windows"][name]["to"] = stamp(time.time())
    time.sleep(12)


DATA.mkdir(mode=0o700)
(work / "models").mkdir(exist_ok=True)
(DATA / "config.json").write_text(json.dumps({"excludedHosts": ["localhost"], "server": {"enabled": True, "port": PORT}}))
(DATA / "config.json").chmod(0o600)
for name, page in PAGES.items():
    words = f"The {page['sound']} report is ready today. Please send the {page['sound']} notes to everyone. "
    subprocess.run(["/usr/bin/say", "-o", str(work / f"{name}.aiff"), words * 2], check=True)
    subprocess.run(["/usr/bin/afconvert", "-f", "WAVE", "-d", "LEI16@44100", "-c", "1", str(work / f"{name}.aiff"), str(work / f"{name}.wav")], check=True)
subprocess.run(["/usr/bin/afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(work / "open.aiff"), str(work / "plain16.wav")], check=True)
server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Site)
threading.Thread(target=server.serve_forever, daemon=True).start()
web = server.server_address[1]
env = dict(os.environ, RECALL_DATA_DIR=str(DATA), RECALL_MODELS_DIR=str(work / "models"), RECALL_KEYCHAIN_SERVICE=f"kept.{os.getpid()}")
result["notes"]["speech model"] = recall("transcribe", str(work / "plain16.wav"))
own = subprocess.Popen([str(app / "Contents/MacOS/RecallApp")], env=env, stdin=subprocess.DEVNULL, stdout=open(work / "app.log", "w"), stderr=subprocess.STDOUT)
threading.Thread(target=own.wait, daemon=True).start()
threading.Thread(target=watch, daemon=True).start()
code = 1
try:
    time.sleep(8)
    for title in ("Start recording", "Done"):
        result["notes"][title] = tool("press", own.pid, title)
        time.sleep(3)
    result["notes"]["call mode"] = recall("call-mode", "on")
    time.sleep(4)
    for name, host, switches in [("open", "127.0.0.1", ()), ("site", "localhost", ()), ("private", "127.0.0.1", (SWITCH,)), ("again", "127.0.0.1", ()), ("turn", "127.0.0.1", ())]:
        if LONG and name not in ("open", "turn"):
            continue
        visit(name, host, *switches)
        say("STEP", len(result["windows"]))
    result["notes"]["pause"] = recall("pause")
    time.sleep(35)
    status("end")
    since, until = stamp(started - 60), stamp(time.time() + 60)
    found = collections.defaultdict(set)
    replies = [("timeline", ask("/v1/timeline", since=since, until=until)), ("transcript", ask("/v1/transcript", since=since, until=until)), ("activity", ask("/v1/activity", since=since, until=until, limit=100))]
    for name, page in PAGES.items():
        for kind in ("title", "address", "text", "sound"):
            replies.append((f"search {name} {kind}", ask("/v1/search", q=page[kind], limit=50)))
    seen = set()
    for source, (status_code, raw) in replies:
        result["notes"][f"reply {source}"] = [status_code, len(raw)]
        try:
            items = list(rows(json.loads(raw)))
        except ValueError:
            continue
        for item in items:
            text = json.dumps(item).lower().replace("**", "")
            for name, page in PAGES.items():
                for kind in ("title", "address", "text", "sound"):
                    word = page[kind].split()[-1] if kind == "sound" else page[kind]
                    if word in text:
                        found[name].add(kind)
                        key = (name, kind, text[:200])
                        if key not in seen and len(result["rows"]) < 80:
                            seen.add(key)
                            result["rows"].append([name, kind, source, {k: str(v)[:260] for k, v in item.items()}])
    if LONG:
        result["long"] = []
        at = started - 60
        while at < time.time() + 60:
            status_code, raw = ask("/v1/timeline", since=stamp(at), until=stamp(at + 20))
            if status_code != 200:
                result["long"].append([stamp(at), status_code])
            else:
                result["long"] += [[r.get("startedAt"), r["windowTitle"], r.get("url"), len(r.get("text") or ""), sorted(k for k in ("title", "address", "text") if PAGES["turnsite"][k] in json.dumps(r).lower())] for r in rows(json.loads(raw)) if r.get("windowTitle")]
            at += 20
    status_code, raw = ask("/v1/frames", since=since, until=until, limit=1000)
    frames = json.loads(raw).get("frames", []) if status_code == 200 else []
    folder = work / "pictures"
    folder.mkdir()
    for frame in frames[:300]:
        status_code, image = ask("/v1/frame", id=frame["id"])
        if status_code == 200:
            (folder / f"{frame['id']}.jpg").write_bytes(image)
    names = sorted(folder.glob("*.jpg"))
    result["notes"]["pictures"] = [len(frames), len(names)]
    result["notes"]["picture times"] = {str(f["id"]): f.get("capturedAt") for f in frames[:300]}
    if names:
        wanted = ",".join(f"{name}={page['color']}" for name, page in PAGES.items())
        for line in tool("colors", 1, wanted, *names).splitlines():
            for pair in line.split()[1:]:
                found[pair.split("=")[0]].add("picture")
    result["saved"] = {name: sorted(found[name]) for name in PAGES}
    code = 0
except Exception as error:
    result["notes"]["stopped"] = repr(error)[-400:]
finally:
    watching.clear()
    recall("quit")
    if own.poll() is None:
        own.kill()
result["states"] = result["windows"]
result["minutes"] = round((time.time() - started) / 60, 1)
seal(result)
say("CHECK ENDED", code)
sys.exit(code)
