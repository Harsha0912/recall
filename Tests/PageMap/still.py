import base64, gzip, http.server, json, os, pathlib, re, subprocess, sys, threading, time, urllib.error, urllib.parse, urllib.request

work, runs = pathlib.Path(sys.argv[1]).resolve(), sys.argv[2:]
HERE = pathlib.Path(__file__).resolve().parent
PORT = 45123
SHADES = ["1FA05A", "F2C200", "2F6FE0", "D8442A"]
KINDS = {"start": 0, "still1": 28, "still2": 28, "change1": 28, "still3": 28, "still4": 28, "change2": 28, "quick1": 1.2, "quick2": 1.2, "quick3": 20, "ending": 24}
PAGES = {name: SHADES[at % 4] for at, name in enumerate(KINDS)}
ORDER = list(PAGES)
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
        lines = "".join(f"<p>Entry {n} about the {name} page: the garden budget needs another look.</p>" for n in range(1, 9))
        script = f"addEventListener('load',()=>fetch('/loaded-{name}'));"
        if name.startswith("change"):
            script += f"setTimeout(()=>{{b.style.background='white';fetch('/moved-{name}');requestAnimationFrame(()=>requestAnimationFrame(()=>fetch('/painted-{name}')))}},15000);"
        if name == "ending":
            script += "setInterval(()=>{b.style.marginLeft=(b.style.marginLeft=='300px'?'0':'300px')},1000);"
        after = ORDER[(ORDER.index(name) + 1) % len(ORDER)]
        page = f"<!doctype html><meta charset=utf-8><title>Page {name}</title><style>html{{background:#{PAGES[name]};font:18px system-ui}}a{{display:block;height:560px;color:black;text-decoration:none}}#b{{width:90px;height:40px}}</style><a href='/{after}'>{lines}<div id=b></div></a><script>{script}</script>".encode()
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


def one(number, name):
    app, data = work / "apps" / f"{name}.app", work / f"data{number}"
    data.mkdir(mode=0o700)
    (data / "config.json").write_text(json.dumps({"server": {"enabled": True, "port": PORT}}))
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

        subprocess.run(["/usr/bin/open", "-a", "Safari", f"http://127.0.0.1:{web}/start"], check=True)
        watch(12)
        pid = int((subprocess.run(["/usr/bin/pgrep", "-x", "Safari"], capture_output=True, text=True).stdout.split() or ["0"])[0])
        tool("front", pid)
        small = json.loads(tool("small", pid) or "{}")
        run["reads"] = [(small.get("window") or {}).get("title"), small.get("windows")]
        watch(4)
        for page in ORDER[1:]:
            events.append([time.time(), "click " + tool("click", pid, 640, 420), page])
            watch(KINDS[page])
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
            wanted = ",".join(f"{at}={shade}" for at, shade in enumerate(SHADES))
            for line in tool("colors", 1, wanted, *names).splitlines():
                path, *found = line.split()
                colors[pathlib.Path(path).stem] = found
        run["frames"] = [[frame.get("capturedAt"), colors.get(str(frame["id"]))] for frame in frames]
        raw = ask("/v1/timeline", since=stamp(began - 60), until=stamp(time.time() + 60)).decode(errors="replace")
        run["moments"] = [raw[max(0, m.start() - 500):m.start() + 200] for m in re.finditer("Page (still|change|quick)", raw)][:20]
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
for number, name in enumerate(runs):
    try:
        one(number, name)
    except Exception as error:
        result["notes"][f"run {number}"] = repr(error)[-300:]
    say("RUN", number, name)
result["states"] = dict(enumerate(result["runs"]))
result["minutes"] = round((time.time() - started) / 60, 1)
seal(result)
