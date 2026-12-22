import base64, gzip, http.server, json, os, pathlib, re, subprocess, sys, threading, time, urllib.error, urllib.parse, urllib.request

work, runs = pathlib.Path(sys.argv[1]).resolve(), sys.argv[2:]
HERE = pathlib.Path(__file__).resolve().parent
PORT = 45123
PAGES = {"light": "F2C200", "secret": "D8442A", "dark": "000000", "after": "2F6FE0", "secret2": "D8442A", "again": "F2C200", "ending": "2F6FE0"}
ORDER = list(PAGES)
HOLD = {"light": 14, "secret": 16, "dark": 14, "after": 14, "secret2": 14, "again": 14, "ending": 24}
events = []
result = {"runs": [], "states": {}, "notes": {}}
started = time.time()


class Site(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        name = urllib.parse.unquote(self.path.strip("/"))
        kind, _, page_name = name.partition("-")
        if kind in ("loaded", "moved", "painted") and page_name in PAGES:
            events.append([time.time(), kind, page_name])
            self.send_response(204)
            return self.end_headers()
        if name not in PAGES:
            return self.send_error(404)
        events.append([time.time(), "asked", name])
        if name.startswith("secret") and not self.headers.get("Host", "").startswith("localhost"):
            return self.send_error(404)
        ink = "#777" if name == "dark" else "black"
        after = ORDER[(ORDER.index(name) + 1) % len(ORDER)]
        host = "localhost" if after.startswith("secret") else "127.0.0.1"
        lines = "".join(f"<p>Entry {n} about the {name} page: the garden budget needs another look.</p>" for n in range(1, 5))
        script = f"addEventListener('load',()=>fetch('/loaded-{name}'));"
        if name == "ending":
            script += "setInterval(()=>{b.style.marginLeft=(b.style.marginLeft=='300px'?'0':'300px')},1000);"
        link = f"href='http://{host}:{web}/{after}'"
        page = f"<!doctype html><meta charset=utf-8><title>Page {name}</title><style>html{{background:#{PAGES[name]};font:18px system-ui}}a{{display:block;height:560px;color:{ink};text-decoration:none}}#b{{width:90px;height:40px;background:white}}</style><a {link}>{lines}{'<div id=b></div>' if name == 'ending' else ''}</a><script>{script}</script>".encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(page)))
        self.end_headers()
        self.wfile.write(page)

    def log_message(self, *_):
        pass


def say(*words):
    print(*words, flush=True)


def tool(name, pid, *words):
    try:
        return subprocess.run([str(work / "tool"), name, str(pid), *map(str, words)], capture_output=True, text=True, timeout=90).stdout.strip()
    except subprocess.TimeoutExpired:
        return ""


def stamp(moment):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(moment))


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


def is_full(pid):
    got = json.loads(tool("small", pid) or "{}")
    return bool((got.get("window") or {}).get("full")) and any(w["frame"][2:] == [1280, 800] or w["frame"][3] >= 780 for w in got.get("windows") or [])


def make_full(pid):
    for attempt in range(6):
        tool("front", pid)
        if attempt % 2 == 0:
            tool("full", pid, "on")
        else:
            tool("key", pid, 3, "ct")
        for _ in range(5):
            time.sleep(1)
            if is_full(pid):
                return attempt + 1
    return 0


def go(page):
    host = "localhost" if page.startswith("secret") else "127.0.0.1"
    return str(subprocess.run(["/usr/bin/open", "-a", "Safari", f"http://{host}:{web}/{page}"], capture_output=True).returncode)


def safari():
    return int((subprocess.run(["/usr/bin/pgrep", "-x", "Safari"], capture_output=True, text=True).stdout.split() or ["0"])[0])


def one(number, name):
    app, data = work / "apps" / f"{name}.app", work / f"data{number}"
    data.mkdir(mode=0o700)
    (data / "config.json").write_text(json.dumps({"excludedHosts": ["localhost"], "server": {"enabled": True, "port": PORT}}))
    (data / "config.json").chmod(0o600)
    env = dict(os.environ, RECALL_DATA_DIR=str(data), RECALL_MODELS_DIR=str(work / "models"), RECALL_VIDEO_SEGMENT_SECONDS="10", RECALL_KEYCHAIN_SERVICE=f"still.{os.getpid()}.{number}")
    run = {"commit": name, "events": [], "looks": [], "frames": [], "moments": []}
    result["runs"].append(run)

    def ask(path, **parameters):
        request = urllib.request.Request(f"http://127.0.0.1:{PORT}{path}?" + urllib.parse.urlencode(parameters))
        request.add_header("Authorization", "Bearer " + (data / "server-token").read_text().strip())
        try:
            with urllib.request.urlopen(request, timeout=30) as reply:
                return reply.read()
        except (urllib.error.URLError, OSError):
            return b""

    def lines():
        try:
            sources = json.loads((data / "app-status.json").read_text()).get("sources") or []
        except (OSError, ValueError):
            return []
        keep = [i for i, line in enumerate(sources) if line.startswith("Visual record")]
        return [line[:330] for i in keep for line in sources[i:i + 4]] + [line[:80] for line in sources if line.startswith("Screen text")]

    began = time.time()
    recall = subprocess.Popen([str(app / "Contents/MacOS/RecallApp")], env=env, stdin=subprocess.DEVNULL, stdout=open(work / f"app{number}.log", "w"), stderr=subprocess.STDOUT)
    threading.Thread(target=recall.wait, daemon=True).start()
    try:
        time.sleep(8)
        for title in ("Start recording", "Done"):
            tool("press", recall.pid, title)
            time.sleep(3)
        time.sleep(8)
        events.clear()

        def watch(seconds):
            until = time.time() + seconds
            while time.time() < until:
                run["looks"].append([time.time(), lines()])
                time.sleep(min(2, max(0.05, until - time.time())))

        subprocess.run(["/usr/bin/open", "-F", "-a", "Safari", f"http://127.0.0.1:{web}/light"], check=True)
        watch(8)
        pid = safari()
        events.append([time.time(), "full on after tries: " + str(make_full(pid)), ""])
        watch(HOLD["light"])
        small = json.loads(tool("small", pid) or "{}")
        run["reads"] = [(small.get("window") or {}).get("title"), (small.get("window") or {}).get("full"), small.get("windows")]
        for page in ORDER[1:]:
            subprocess.run(["/usr/bin/pkill", "-x", "NotificationCenter"])
            time.sleep(1)
            tool("front", pid)
            events.append([time.time(), "open " + go(page), page])
            watch(HOLD[page])
            if not any(e[1] == "loaded" and e[2] == page for e in events):
                tool("front", pid)
                events.append([time.time(), "second open " + go(page), page])
                watch(HOLD[page])
            shot = work / "now.png"
            subprocess.run(["/usr/sbin/screencapture", "-x", str(shot)], capture_output=True, timeout=20)
            subprocess.run(["/usr/bin/sips", "-Z", "420", "-s", "format", "jpeg", "-s", "formatOptions", "40", str(shot), "--out", str(work / "now.jpg")], capture_output=True)
            if (work / "now.jpg").exists():
                run.setdefault("screens", {})[page] = base64.b64encode((work / "now.jpg").read_bytes()).decode()
            run.setdefault("windows", {})[page] = tool("screen", pid).splitlines()
            events.append([time.time(), "still full " + str(is_full(pid)), page])
        run["events"] = list(events)
        subprocess.run(["/usr/bin/pkill", "-x", "Safari"])
        time.sleep(3)
        env_recall = [str(app / "Contents/MacOS/recall"), "pause"]
        subprocess.run(env_recall, env=env, stdin=subprocess.DEVNULL, capture_output=True, timeout=60)
        time.sleep(10)
        frames, same = [], 0
        for _ in range(12):
            before = len(frames)
            frames = json.loads(ask("/v1/frames", since=stamp(began - 60), until=stamp(time.time() + 60), limit=1000) or b"{}").get("frames", [])
            same = same + 1 if frames and len(frames) == before else 0
            if same == 2:
                break
            time.sleep(5)
        run["end"] = lines()
        folder = work / f"pictures{number}"
        folder.mkdir()
        for frame in frames[:200]:
            image = ask("/v1/frame", id=frame["id"])
            if image:
                (folder / f"{frame['id']}.jpg").write_bytes(image)
        colors = {}
        names = sorted(folder.glob("*.jpg"))
        if names:
            wanted = ",".join(f"{shade}={shade}" for shade in sorted(set(PAGES.values()) - {"000000"}))
            for line in tool("light", 1, *names).splitlines():
                path, *found = line.split()
                run.setdefault("light", {})[pathlib.Path(path).stem] = found
            for line in tool("colors", 1, wanted, *names).splitlines():
                path, *found = line.split()
                colors[pathlib.Path(path).stem] = found
        for name in [n for n in names if int((run.get("light", {}).get(n.stem) or ["99"])[0]) < 12][:5]:
            small = work / "small.jpg"
            subprocess.run(["/usr/bin/sips", "-Z", "560", "-s", "format", "jpeg", "-s", "formatOptions", "50", str(name), "--out", str(small)], capture_output=True)
            run.setdefault("shots", {})[name.stem] = base64.b64encode(small.read_bytes()).decode()
        run["ids"] = {str(frame["id"]): frame.get("capturedAt") for frame in frames}
        run["frames"] = [[frame.get("capturedAt"), colors.get(str(frame["id"])), run.get("light", {}).get(str(frame["id"]))] for frame in frames]
        raw = ask("/v1/timeline", since=stamp(began - 60), until=stamp(time.time() + 60)).decode(errors="replace")
        run["moments"] = [raw[max(0, m.start() - 500):m.start() + 200] for m in re.finditer("Page (light|secret|dark|popups|after|again)", raw)][:20]
    finally:
        try:
            subprocess.run([str(app / "Contents/MacOS/recall"), "quit"], env=env, stdin=subprocess.DEVNULL, capture_output=True, timeout=60)
        except subprocess.TimeoutExpired:
            pass
        if recall.poll() is None:
            recall.kill()
        time.sleep(4)


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Site)
threading.Thread(target=server.serve_forever, daemon=True).start()
web = server.server_address[1]
(work / "models").mkdir(exist_ok=True)
if runs == ["first"]:
    subprocess.run(["/usr/bin/open", "-F", "-a", "Safari", f"http://127.0.0.1:{web}/light"], check=True)
    time.sleep(8)
    tries = make_full(safari())
    time.sleep(3)
    try:
        say(subprocess.run([str(work / "bare")], capture_output=True, text=True, timeout=60).stdout.strip())
    except subprocess.TimeoutExpired:
        say("BARE no answer")
    say("FULL SCREEN after tries", tries)
    go("secret")
    time.sleep(6)
    say("STILL FULL", is_full(safari()))
    moved = any(e[1] == "loaded" and e[2] == "secret" for e in events)
    say("NEXT PAGE", moved)
    tries = tries if moved else 0
    tool("full", safari(), "off")
    time.sleep(3)
    subprocess.run(["/usr/bin/pkill", "-x", "Safari"])
    sys.exit(0 if tries else 9)
for number, name in enumerate(runs):
    try:
        one(number, name)
    except Exception as error:
        result["notes"][f"run {number}"] = repr(error)[-300:]
    say("RUN", number, name)
result["states"] = dict(enumerate(result["runs"]))
result["minutes"] = round((time.time() - started) / 60, 1)
seal(result)
