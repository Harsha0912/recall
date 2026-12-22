import base64, gzip, http.server, json, os, pathlib, re, subprocess, sys, threading, time, urllib.error, urllib.parse, urllib.request

work, runs = pathlib.Path(sys.argv[1]).resolve(), sys.argv[2:]
HERE = pathlib.Path(__file__).resolve().parent
PORT = 45123
PAGES = {"still": "1FA05A", "moving": "E0218A", "still again": "F2C200"}
result = {"runs": [], "states": {}, "notes": {}}
started = time.time()


class Site(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        name = urllib.parse.unquote(self.path.strip("/"))
        if name not in PAGES:
            return self.send_error(404)
        lines = "".join(f"<p>Entry {n} about the {name} page: the garden budget needs another look.</p>" for n in range(1, 9))
        moves = "<div id=b style='width:220px;height:120px;background:white'></div><script>setInterval(()=>{b.style.marginLeft=(b.style.marginLeft=='300px'?'0':'300px')},1000)</script>" if name == "moving" else ""
        page = f"<!doctype html><meta charset=utf-8><title>Page {name}</title><style>html{{background:#{PAGES[name]};font:18px system-ui}}</style>{lines}{moves}".encode()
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
    env = dict(os.environ, RECALL_DATA_DIR=str(data), RECALL_MODELS_DIR=str(work / "models"), RECALL_KEYCHAIN_SERVICE=f"still.{os.getpid()}.{number}")
    run = {"commit": name, "pages": {}, "frames": [], "moments": []}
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
        for page in PAGES:
            seen = {"from": time.time(), "looks": []}
            run["pages"][page] = seen
            subprocess.run(["/usr/bin/open", "-a", "Safari", f"http://127.0.0.1:{web}/{urllib.parse.quote(page)}"], check=True)
            time.sleep(2)
            pid = int((subprocess.run(["/usr/bin/pgrep", "-x", "Safari"], capture_output=True, text=True).stdout.split() or ["0"])[0])
            tool("front", pid)
            for look in range(12):
                small = json.loads(tool("small", pid) or "{}")
                seen["looks"].append({"at": round(time.time() - seen["from"], 1), "front": small.get("front"), "title": (small.get("window") or {}).get("title"), "areas": [a.get("url") for a in small.get("tree", {}).get("areas", [])], "windows": small.get("windows"), "status": lines()})
                if look in (2, 10):
                    shot = work / "shot.png"
                    subprocess.run(["/usr/sbin/screencapture", "-x", str(shot)], capture_output=True)
                    seen["looks"][-1]["on screen"] = tool("colors", pid, f"page={PAGES[page]}", shot).split(" ", 1)[1:]
                time.sleep(3)
            subprocess.run(["/usr/bin/pkill", "-x", "Safari"])
            seen["to"] = time.time()
            time.sleep(9)
        env_recall = [str(app / "Contents/MacOS/recall"), "pause"]
        subprocess.run(env_recall, env=env, stdin=subprocess.DEVNULL, capture_output=True, timeout=60)
        time.sleep(10)
        run["end"] = lines()
        frames = json.loads(ask("/v1/frames", since=stamp(began - 60), until=stamp(time.time() + 60), limit=1000) or b"{}").get("frames", [])
        folder = work / f"pictures{number}"
        folder.mkdir()
        for frame in frames[:200]:
            image = ask("/v1/frame", id=frame["id"])
            if image:
                (folder / f"{frame['id']}.jpg").write_bytes(image)
        colors = {}
        names = sorted(folder.glob("*.jpg"))
        if names:
            wanted = ",".join(f"{name.replace(' ', '-')}={shade}" for name, shade in PAGES.items())
            for line in tool("colors", 1, wanted, *names).splitlines():
                path, *found = line.split()
                colors[pathlib.Path(path).stem] = found
        run["frames"] = [[frame.get("capturedAt"), colors.get(str(frame["id"]))] for frame in frames]
        raw = ask("/v1/timeline", since=stamp(began - 60), until=stamp(time.time() + 60)).decode(errors="replace")
        run["moments"] = [raw[max(0, m.start() - 500):m.start() + 200] for m in re.finditer("Page (still|moving)", raw)][:8]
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
