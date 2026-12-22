import base64, gzip, http.server, json, os, pathlib, subprocess, sys, threading, time

work, browser, binary = pathlib.Path(sys.argv[1]), sys.argv[2], sys.argv[3]
HERE = pathlib.Path(__file__).resolve().parent
began = time.time()
goal = {"path": "/plain"}
LINES = "".join(f"<p>Row {n}: the garden budget needs another look before spring.</p>" for n in range(12))
STORY = "".join(f"<p>Part {n}. " + "The harbor club walked along the water and talked about the seeds for spring. " * 8 + "</p>" for n in range(8))
FOLLOW = "<script>setInterval(async()=>{try{const t=await(await fetch('/goal')).text();if(t!==location.pathname+location.hash)location.href=t}catch(e){}},300)</script>"
DRAW = "<canvas id=c width=1400 height={0}></canvas><script>const x=c.getContext('2d');x.font='28px sans-serif';for(let i=0;i<{0}/40;i++)x.fillText('Drawn row '+i+' about the garden',20,40+i*40)</script>"
PAGES = {
    "/plain": LINES,
    "/long": "".join(f"<p>Line {n} of a long page about seeds.</p>" for n in range(400)) + "<p id=end>The end</p>",
    "/drawn": DRAW.format(600),
    "/drawn-long": DRAW.format(5000) + "<div id=end></div>",
    "/frames": LINES + "<iframe src=/inner width=500 height=200></iframe>",
    "/inner": "<p>Text in a frame about tulips.</p>",
    "/story": f"<article><h1>A walk by the harbor</h1>{STORY}</article>",
    "/form": "<form><input type=text value='Beans'><input type=password value='made-up'></form>" + LINES,
}


def pdf():
    text = b"BT /F1 24 Tf 60 700 Td (A made-up paper about the garden budget) Tj ET"
    parts = [b"<</Type/Catalog/Pages 2 0 R>>", b"<</Type/Pages/Kids[3 0 R]/Count 1>>", b"<</Type/Page/Parent 2 0 R/MediaBox[0 0 612 792]/Contents 4 0 R/Resources<</Font<</F1 5 0 R>>>>>>", b"<</Length %d>>stream\n%s\nendstream" % (len(text), text), b"<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>"]
    out, places = b"%PDF-1.4\n", []
    for n, part in enumerate(parts, 1):
        places.append(len(out))
        out += b"%d 0 obj%s endobj\n" % (n, part)
    start = len(out)
    out += b"xref\n0 6\n0000000000 65535 f \n" + b"".join(b"%010d 00000 n \n" % p for p in places)
    return out + b"trailer<</Size 6/Root 1 0 R>>\nstartxref\n%d\n%%%%EOF" % start


class Site(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        path = self.path.split("?")[0]
        kind, extra = "text/html; charset=utf-8", {}
        if path == "/goal":
            body = goal["path"].encode()
        elif path == "/paper.pdf":
            body, kind = pdf(), "application/pdf"
        elif path == "/seeds.bin":
            body, kind, extra = b"seeds" * 1000, "application/octet-stream", {"Content-Disposition": "attachment; filename=seeds.bin"}
        elif path in PAGES:
            body = f"<!doctype html><title>Page {path[1:]}</title><body>{PAGES[path]}{'' if path == '/inner' else FOLLOW}".encode()
        else:
            return self.send_error(404)
        self.send_response(200)
        for name, value in {"Content-Type": kind, "Content-Length": str(len(body)), "Cache-Control": "no-store", **extra}.items():
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass


def say(*words):
    print(*words, flush=True)


def tool(*words):
    try:
        return subprocess.run([str(work / "tool"), words[0], str(pid), *map(str, words[1:])], capture_output=True, text=True, timeout=30).stdout.strip()
    except subprocess.TimeoutExpired:
        return ""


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


def field(step):
    time.sleep(1.2)
    try:
        rows = json.loads(tool("about", "AXTextField", "AXWindow") or "[]")
    except ValueError:
        rows = []
    shown = [[row.get("AXIdentifier", "")[:40], row.get("AXTitle"), row.get("AXValue"), row.get("AXFocused")] for row in rows]
    found = json.loads(tool("small") or "{}").get("tree", {})
    result["notes"][f"field {step}"] = [shown, [area.get("url") for area in found.get("areas") or []]]
    say("FIELD", step)


def typing(kind):
    tool("front")
    field(f"{kind}, before")
    tool("key", 37, "c")
    field(f"{kind}, chosen")
    tool("write", "news.example.com")
    field(f"{kind}, typed")
    tool("click", 700, 500)
    field(f"{kind}, page clicked")
    tool("key", 37, "c")
    tool("write", "news.example.com")
    tool("key", 48, "t")
    field(f"{kind}, other page")
    tool("key", 48, "ts")
    field(f"{kind}, back")
    tool("key", 53)
    tool("key", 53)
    field(f"{kind}, escape")


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Site)
threading.Thread(target=server.serve_forever, daemon=True).start()
web = f"http://127.0.0.1:{server.server_address[1]}"
safari = browser == "safari"
result = {"browser": browser, "states": {}, "start": [], "notes": {}}
profile = work / "profile"
running = []


def launch(*words):
    if safari:
        subprocess.run(["/usr/bin/open", "-a", "Safari", words[-1]], check=True)
        time.sleep(1)
        return int(subprocess.run(["/usr/bin/pgrep", "-x", "Safari"], capture_output=True, text=True).stdout.split()[0])
    if browser == "firefox":
        profile.mkdir(exist_ok=True)
        (profile / "user.js").write_text("".join(f'user_pref("{name}", {value});\n' for name, value in {"browser.preonboarding.enabled": "false", "browser.aboutwelcome.enabled": "false", "browser.shell.checkDefaultBrowser": "false", "datareporting.policy.dataSubmissionEnabled": "false", "browser.startup.homepage_override.mstone": '"ignore"'}.items()))
        process = subprocess.Popen([binary, "-profile", str(profile), *[w for w in words if not w.startswith("--app")]], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        running.append(process)
        return running[0].pid
    process = subprocess.Popen([binary, f"--user-data-dir={profile}", "--no-first-run", "--no-default-browser-check", "--use-mock-keychain", "--password-store=basic", *words], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    running.append(process)
    return process.pid


def look(name, wait=1.5):
    time.sleep(wait)
    tool("front")
    answer = tool("map")
    result["states"][name] = json.loads(answer) if answer.startswith("{") else None
    say("STATE", name, bool(answer))


def go(path, wait=1.8):
    goal["path"] = path
    time.sleep(wait)


def small(step):
    answer = tool("small")
    if answer.startswith("{"):
        found = json.loads(answer)
        tree = found.get("tree", {})
        result["start"].append({"at": round(time.time() - opened, 1), "step": step, "areas": tree.get("areas"), "count": tree.get("count"), "inside": sum(tree.get("inside", {}).values()), "document": found.get("window", {}).get("document"), "front": found["front"]})


try:
    pid = 0
    opened = time.time()
    pid = launch(web + "/plain")
    answers = []
    while "true" not in answers and len(answers) < 5:
        answers.append(tool("access"))
        time.sleep(3)
    result["notes"]["access"] = answers
    if "true" not in answers:
        raise RuntimeError("no access")
    if safari and len(sys.argv) > 4:
        time.sleep(3)
        launch(web + "/story")
        goal["path"] = "/story"
        time.sleep(3)
        typing("page")
        launch(web + "/paper.pdf")
        time.sleep(4)
        typing("paper")
        tool("key", 13, "c")
        time.sleep(1)
        for path in ("paper.pdf", "story"):
            tool("front")
            tool("key", 17, "c")
            time.sleep(1.5)
            tool("write", web.replace("http://", "") + "/" + path)
            tool("key", 36)
            for wait in range(4):
                field(f"{path} opened, look {wait}")
        raise RuntimeError("only typing")
    for step, seconds in [("nothing asked", 12), ("AXManualAccessibility", 10), ("AXEnhancedUserInterface", 10)]:
        if step.startswith("AX"):
            result["notes"][step] = tool("ask", step)
        until = time.time() + seconds
        tool("front")
        while time.time() < until:
            small(step)
            time.sleep(1)
        look(f"plain, {step}", 0)
    look("plain", 0)
    for path, name in [("/long", "long"), ("/long#end", "long, scrolled"), ("/drawn", "drawn"), ("/drawn-long", "drawn, long"), ("/drawn-long#end", "drawn, scrolled"), ("/frames", "frames"), ("/form", "form")]:
        go(path)
        look(name, 0)
    go("/plain")
    tool("key", 3, "c")
    look("find bar")
    tool("key", 53)
    go("/drawn")
    tool("key", 3, "tc")
    look("full screen, drawn", 3)
    go("/plain")
    look("full screen", 0)
    tool("key", 3, "tc")
    time.sleep(3)
    tool("key", 37 if safari else 11, "cs")
    look("side list or bookmarks bar", 2)
    tool("key", 37 if safari else 11, "cs")
    if safari:
        go("/story")
        tool("key", 15, "cs")
        look("reader", 2.5)
        tool("key", 15, "cs")
        go("/plain")
        tool("key", 43, "c")
        time.sleep(2)
        result["notes"]["advanced"] = tool("press", "Advanced")
        time.sleep(1.5)
        look("settings", 0)
        result["notes"]["developer setting"] = tool("press", "Show features for web developers")
        time.sleep(1)
        tool("key", 13, "c")
        time.sleep(1)
        tool("key", 34, "co")
        look("developer tools", 4)
        tool("key", 34, "co")
        time.sleep(1)
    else:
        tool("key", 34, "co")
        look("developer tools", 4)
        tool("key", 34, "co")
        time.sleep(1)
    go("/plain")
    launch(web + "/paper.pdf")
    look("paper", 4)
    result["notes"]["paper about"] = tool("about", "AXPDFPluginSubrole", "AXPage", "AXTextField", "AXWindow", "AXImage")
    launch(web + "/plain")
    look("two pages open", 3)
    if not safari:
        launch("--app=" + web + "/story")
        goal["path"] = "/story"
        look("page as an app", 3)
        tool("key", 13, "c")
        goal["path"] = "/plain"
        time.sleep(1)
    go("/seeds.bin", 2.5)
    goal["path"] = "/plain"
    look("download", 0)
except Exception as error:
    result["notes"]["stopped"] = repr(error)[-300:]
finally:
    for process in running:
        process.terminate()
    if safari:
        subprocess.run(["/usr/bin/osascript", "-e", 'with timeout of 5 seconds\ntell application "Safari" to quit\nend timeout'], capture_output=True)
result["minutes"] = round((time.time() - began) / 60, 1)
seal(result)
say("MAP RAN", len(result["states"]), "STATES")
