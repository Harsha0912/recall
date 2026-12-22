import http.server, json, os, pathlib, subprocess, sys, threading, time, urllib.error, urllib.parse, urllib.request

work, app = pathlib.Path(sys.argv[1]).resolve(), pathlib.Path(sys.argv[2])
DATA, PORT = work / "data", 45123
WORDS = {"safari": ("mirotavel", "sefruna"), "chrome": ("bolandrique", "dundrimo"), "edge": ("tavisholm", "quandori"), "brave": ("parlogrive", "hesperdu"), "vivaldi": ("ormeskiff", "wexlanth"), "opera": ("jolvantrek", "carvenol")}
PROGRAMS = {"chrome": "Google Chrome", "edge": "Microsoft Edge", "brave": "Brave Browser", "vivaldi": "Vivaldi", "opera": "Opera"}


class Site(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        name = self.path.strip("/").split("?")[0]
        if name not in WORDS:
            return self.send_error(404)
        body, title = WORDS[name]
        page = f"<!doctype html><meta charset=utf-8><title>Page {title}</title>" + "".join(f"<p>Entry {n} about {body}: the garden budget needs another look before spring.</p>" for n in range(1, 13))
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(page)))
        self.end_headers()
        self.wfile.write(page.encode())

    def log_message(self, *_):
        pass


def say(*words):
    print(*words, flush=True)


def tool(name, pid, *words):
    try:
        return subprocess.run([str(work / "tool"), name, str(pid), *words], capture_output=True, text=True, timeout=30).stdout.strip()
    except subprocess.TimeoutExpired:
        return ""


def press(pid, title):
    return tool("press", pid, title)


def ask(path, **parameters):
    request = urllib.request.Request(f"http://127.0.0.1:{PORT}{path}?" + urllib.parse.urlencode(parameters))
    request.add_header("Authorization", "Bearer " + (DATA / "server-token").read_text().strip())
    try:
        with urllib.request.urlopen(request, timeout=30) as reply:
            return json.loads(reply.read())
    except (OSError, ValueError) as error:
        return {"error": str(error)}


def results(word):
    return [r for r in ask("/v1/search", q=word, limit=20).get("results", []) if word in json.dumps(r).lower()]


DATA.mkdir(mode=0o700)
(work / "models").mkdir(exist_ok=True)
(DATA / "config.json").write_text(json.dumps({"server": {"enabled": True, "port": PORT}}))
(DATA / "config.json").chmod(0o600)
server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Site)
threading.Thread(target=server.serve_forever, daemon=True).start()
web = f"http://127.0.0.1:{server.server_address[1]}"
env = dict(os.environ, RECALL_DATA_DIR=str(DATA), RECALL_MODELS_DIR=str(work / "models"), RECALL_KEYCHAIN_SERVICE=f"saved.{os.getpid()}")
recall = subprocess.Popen([str(app / "Contents/MacOS/RecallApp")], env=env, stdin=subprocess.DEVNULL, stdout=open(work / "app.log", "w"), stderr=subprocess.STDOUT)
threading.Thread(target=recall.wait, daemon=True).start()
trees = {}
code = 1
try:
    time.sleep(8)
    for title in ("Start recording", "Done"):
        say("PRESS", title, press(recall.pid, title))
        time.sleep(3)
    for name in WORDS:
        program = PROGRAMS.get(name)
        if program:
            binary = work / "apps" / f"{program}.app/Contents/MacOS/{program}"
            if not binary.exists():
                say("BROWSER", name, "not here")
                continue
            process = subprocess.Popen([str(binary), f"--user-data-dir={work / name}", "--no-first-run", "--no-default-browser-check", "--use-mock-keychain", "--password-store=basic", f"{web}/{name}"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            pid = process.pid
        else:
            subprocess.run(["/usr/bin/open", "-a", "Safari", f"{web}/{name}"], check=True)
            time.sleep(1)
            pid = int(subprocess.run(["/usr/bin/pgrep", "-x", "Safari"], capture_output=True, text=True).stdout.split()[0])
        time.sleep(6)
        tool("front", pid)
        time.sleep(24)
        found = json.loads(tool("small", pid) or "{}")
        trees[name] = found
        tree = found.get("tree", {})
        say("SCREEN", name, "front", found.get("front"), "title", (found.get("window") or {}).get("title"), "pages", len(tree.get("areas", [])), "items in page", sum(tree.get("inside", {}).values()))
        if program:
            process.terminate()
        else:
            subprocess.run(["/usr/bin/pkill", "-x", "Safari"])
        time.sleep(5)
    time.sleep(5)
    state = json.loads((DATA / "app-status.json").read_text())
    say("STATUS", state.get("state"), json.dumps(state.get("sources"))[:1200])
    for name, (body, title) in WORDS.items():
        rows = results(title)
        say("SAVED", name, "page text", len(results(body)), "title", len(rows), "text", json.dumps([{k: str(v)[:420] for k, v in row.items() if k in ("app", "bundleID", "title", "windowTitle", "url", "text", "snippet", "source")} for row in rows[:2]]))
    code = 0
finally:
    try:
        subprocess.run([str(app / "Contents/MacOS/recall"), "quit"], env=env, stdin=subprocess.DEVNULL, capture_output=True, timeout=60)
    except subprocess.TimeoutExpired:
        pass
    if recall.poll() is None:
        recall.kill()
sys.exit(code)
