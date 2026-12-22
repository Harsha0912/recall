import base64, gzip, http.server, json, os, pathlib, subprocess, sys, threading, time

work, browser, binary, runs = pathlib.Path(sys.argv[1]).resolve(), sys.argv[2], sys.argv[3], sys.argv[4:]
HERE = pathlib.Path(__file__).resolve().parent
ROWS = "".join(f"<section><h2>Part {n}</h2><p>The harbor club walked along the water and talked about <a href=#{n}>the seeds</a> for spring.</p><ul><li>beans<li>peas<li>corn</ul></section>" for n in range(500))
PAGES = {
    "still": ROWS,
    "feed": "<div id=f></div><script>let n=0;setInterval(()=>{const p=document.createElement('p');p.textContent='Row '+(++n)+' about the garden budget';f.prepend(p);if(f.children.length>200)f.lastChild.remove()},100)</script>",
    **{f"load{n}": ROWS for n in range(12)},
}
result = {"browser": browser, "runs": [], "states": {}, "notes": {}}
loads = []
started = time.time()


class Site(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        name, _, query = self.path.strip("/").partition("?")
        if name == "took":
            loads.append(float(query))
            self.send_response(204)
            return self.end_headers()
        if name not in PAGES:
            return self.send_error(404)
        number = int(name[4:]) if name.startswith("load") else None
        after = f"setTimeout(()=>location.href='/load{number + 1}',3000)" if number is not None and number < 11 else ""
        page = f"<!doctype html><meta charset=utf-8><title>Page {name}</title><body>{PAGES[name]}<script>addEventListener('load',()=>requestAnimationFrame(()=>setTimeout(()=>{{fetch('/took?'+performance.now());{after}}})))</script>".encode()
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
        return subprocess.run([str(work / "tool"), name, str(pid), *map(str, words)], capture_output=True, text=True, timeout=60).stdout.strip()
    except subprocess.TimeoutExpired:
        return ""


def seconds(text):
    total = 0.0
    for part in text.replace("-", ":").split(":"):
        total = total * 60 + float(part)
    return total


def used(mark):
    cpu, memory, count = 0.0, 0, 0
    for line in subprocess.run(["/bin/ps", "-axww", "-o", "time=,rss=,command="], capture_output=True, text=True).stdout.splitlines():
        spent, size, command = line.split(None, 2)
        if mark in command:
            cpu, memory, count = cpu + seconds(spent), memory + int(size), count + 1
    return cpu, memory / 1024, count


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
    app, data, profile = work / "apps" / f"{name}.app", work / f"data{number}", work / f"profile{number}"
    data.mkdir(mode=0o700)
    env = dict(os.environ, RECALL_DATA_DIR=str(data), RECALL_MODELS_DIR=str(work / "models"), RECALL_KEYCHAIN_SERVICE=f"cost.{os.getpid()}.{number}")
    run = {"commit": name, "steps": []}
    result["runs"].append(run)
    recall = subprocess.Popen([str(app / "Contents/MacOS/RecallApp")], env=env, stdin=subprocess.DEVNULL, stdout=open(work / f"app{number}.log", "w"), stderr=subprocess.STDOUT)
    threading.Thread(target=recall.wait, daemon=True).start()
    switches = [f"--user-data-dir={profile}", "--no-first-run", "--no-default-browser-check", "--use-mock-keychain", "--password-store=basic"]
    main = None
    try:
        time.sleep(8)
        for title in ("Start recording", "Done"):
            tool("press", recall.pid, title)
            time.sleep(3)
        for page, wait in (("still", 45), ("feed", 45), ("load0", 48)):
            opened = subprocess.Popen([binary, *switches, f"http://127.0.0.1:{web}/{page}"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            main = main or opened
            loads.clear()
            time.sleep(4)
            tool("front", main.pid)
            time.sleep(0 if page == "load0" else 6)
            if not any(w["title"].startswith("Page ") for w in json.loads(tool("titles", main.pid) or "{}").get("accessibility", [])):
                looked = json.loads(tool("map", main.pid) or "{}")
                words = [[x["r"], x.get("t"), x.get("d"), x.get("v")] for x in looked.get("tree", {}).get("outside", []) if any(x.get(k) for k in "tdv")]
                result["notes"][f"blank {number} {page}"] = [main.poll(), opened.poll(), looked.get("front"), looked.get("window"), tool("titles", main.pid), words[:60], subprocess.run(["/bin/ps", "-axww", "-o", "stat=,command="], capture_output=True, text=True).stdout.count(str(profile))]
                tool("key", main.pid, 53)
                time.sleep(5)
            before, own = used(str(profile)), used(str(app / "Contents/MacOS/RecallApp"))
            begun = time.time()
            time.sleep(wait)
            after, own_after = used(str(profile)), used(str(app / "Contents/MacOS/RecallApp"))
            took = time.time() - begun
            looked = json.loads(tool("small", main.pid) or "{}")
            run["steps"].append({
                "page": page, "browser": round(100 * (after[0] - before[0]) / took, 1), "memory": round(after[1]), "processes": after[2],
                "recall": round(100 * (own_after[0] - own[0]) / took, 1), "loads": [round(x) for x in loads],
                "front": looked.get("front"), "title": (looked.get("window") or {}).get("title"), "areas": len((looked.get("tree") or {}).get("areas", [])),
            })
            tool("key", main.pid, 13, "c")
            time.sleep(2)
        try:
            run["end"] = [line[:200] for line in json.loads((data / "app-status.json").read_text()).get("sources") or [] if line.startswith("Screen text")]
        except (OSError, ValueError) as error:
            run["end"] = str(error)
    finally:
        if main:
            main.terminate()
            try:
                main.wait(15)
            except subprocess.TimeoutExpired:
                main.kill()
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
