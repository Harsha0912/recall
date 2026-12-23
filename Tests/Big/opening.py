import json, os, pathlib, re, select, subprocess, sys, threading, time

work, limit = pathlib.Path(sys.argv[1]), float(sys.argv[2])
APP, EYES = work / "Recall.app", work / "eyes"
began = start_all = time.time()
bad = []


def say(*parts):
    print(*parts, flush=True)


def run(*command, limit=60, env=None):
    try:
        done = subprocess.run([str(c) for c in command], stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=limit, env=env)
        return (done.stdout + done.stderr).strip()
    except subprocess.TimeoutExpired:
        return f"TIMED OUT after {limit}s"


def footprint(pid):
    found = re.search(r"phys_footprint:\s*([\d.]+)\s*(KB|MB|GB)", run("/usr/bin/footprint", "-p", pid, limit=30))
    if found:
        return round(float(found[1]) * {"KB": 1 / 1024, "MB": 1, "GB": 1024}[found[2]])
    kept = run("/bin/ps", "-o", "rss=", "-p", pid).strip()
    return f"resident {round(int(kept) / 1024)}" if kept.isdigit() else "unknown"


class Recall:
    def __init__(self, name, base):
        self.data = work / "now"
        run("/bin/rm", "-rf", self.data)
        run("/bin/cp", "-cR", work / base, self.data, limit=300)
        self.env = dict(os.environ, RECALL_DATA_DIR=str(self.data), RECALL_MODELS_DIR=str(work / "models"), RECALL_KEYCHAIN_SERVICE="invalid.recall.window.big", RECALL_TEST_HOOKS="1")
        self.env.pop("RECALL_CLOUD_JOB")
        start = time.monotonic()
        self.process = subprocess.Popen([str(APP / "Contents/MacOS/RecallApp")], env=self.env, stdin=subprocess.DEVNULL, stdout=open(work / "app.log", "a"), stderr=subprocess.STDOUT)
        threading.Thread(target=self.process.wait, daemon=True).start()
        last, seen = None, []
        while time.monotonic() - start < 90:
            try:
                status = json.loads((self.data / "app-status.json").read_text())
            except (OSError, ValueError):
                status = {}
            now = status.get("state") if status.get("pid") == self.process.pid else None
            if now and now != last:
                last = now
                seen.append(f"{now} {round((time.monotonic() - start) * 1000)} ms")
            if now in ("recording", "error"):
                break
            time.sleep(0.01)
        say("OPENED", name, "|", ", ".join(seen), "|", (status.get("message") or "")[:120])
        if last != "recording":
            bad.append(f"{name} not recording")
        time.sleep(15)

    def quit(self):
        run(APP / "Contents/MacOS/recall", "quit", limit=40, env=self.env)
        try:
            self.process.wait(40)
        except subprocess.TimeoutExpired:
            self.process.kill()
            bad.append("the app did not quit")

    def eyes(self, *parts, limit=90):
        out = run(EYES, parts[0], self.process.pid, *parts[1:], limit=limit, env=dict(os.environ))
        line = next((l for l in out.splitlines() if l.startswith("JSON ")), None)
        return json.loads(line[5:]) if line else {"error": out[-200:] or "no answer"}


class Session:
    def __init__(self, recall):
        self.errors = open(work / "mcp.log", "a")
        start = time.monotonic()
        self.process = subprocess.Popen([str(APP / "Contents/MacOS/recall"), "mcp"], env=recall.env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self.errors)
        self.id, self.rest = 0, b""
        self.ask("initialize", {"protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": {"name": "big", "version": "1"}})
        self.process.stdin.write(b'{"jsonrpc":"2.0","method":"notifications/initialized"}\n')
        self.process.stdin.flush()
        self.started = round((time.monotonic() - start) * 1000)

    def ask(self, method, params, limit=120):
        self.id += 1
        self.process.stdin.write(json.dumps({"jsonrpc": "2.0", "id": self.id, "method": method, "params": params}).encode() + b"\n")
        self.process.stdin.flush()
        end = time.monotonic() + limit
        while time.monotonic() < end:
            while b"\n" in self.rest:
                line, self.rest = self.rest.split(b"\n", 1)
                reply = json.loads(line)
                if reply.get("id") == self.id:
                    return reply
            if select.select([self.process.stdout], [], [], 1)[0]:
                part = os.read(self.process.stdout.fileno(), 1 << 20)
                if not part:
                    return {"error": "closed"}
                self.rest += part
        return {"error": "timed out"}

    def search(self, label, words, since=None, there=True):
        start = time.monotonic()
        reply = self.ask("tools/call", {"name": "search", "arguments": {"q": words, **({"since": since} if since else {})}})
        took = round((time.monotonic() - start) * 1000)
        content = "".join(c.get("text", "") for c in reply.get("result", {}).get("content", []))
        failed = "error" in reply or reply.get("result", {}).get("isError")
        found = f"about the {words}" in content.lower() or f"the {words} page" in content.lower()
        say("AI", label, "|", words, "| since", since, "|", took, "ms", "| found", found, "|", content[:200].replace("\n", " ") if failed or not content else f"{len(content)} letters")
        if failed or found != there:
            bad.append(f"ai {label} {words}")

    def close(self):
        say("AI MEMORY", footprint(self.process.pid), "MB, started in", self.started, "ms")
        self.process.stdin.close()
        try:
            self.process.wait(20)
        except subprocess.TimeoutExpired:
            self.process.kill()


PLAIN = {"paused": False, "callMode": False, "visualRecordEnabled": False}
ALL = {"paused": False, "callMode": True, "visualRecordEnabled": True}
WORDS = ["harbor violin", "cobalt teapot", "juniper kettle", "walnut ladder", "marigold lantern", "saffron bicycle"]


def settings(base, control, pictures):
    (work / base / "control.json").write_text(json.dumps(control))
    config = {"transcriptionTier": "auto" if "small" in base or base == "short" else "heavy", "storage": {"budgetGB": 1000, "textRetentionDays": 3650}, "audio": {"retentionDays": 3650}, "visualRecord": {"enabled": pictures, "retentionDays": 3650}}
    (work / base / "config.json").write_text(json.dumps(config))
    for name in ("control.json", "config.json"):
        (work / base / name).chmod(0o600)


def size(folder):
    return sum(f.stat().st_size for f in folder.rglob("*") if f.is_file()) if folder.exists() else 0


def downloads(speech, least, most):
    last, same, start = -1, 0, time.time()
    while time.time() - start < most and same < 3:
        now = size(work / "models") + size(speech)
        same = same + 1 if now == last and time.time() - start > least else 0
        last = now
        time.sleep(4)
    say("MODELS search", round(size(work / "models") / 1e6), "MB, speech", round(size(speech) / 1e6), "MB after", round(time.time() - start), "s")


def warm():
    speech = pathlib.Path.home() / "Library/Application Support/FluidAudio"
    settings("short", ALL, True)
    recall = Recall("warm up, doesn't count", "short")
    player = subprocess.Popen(["/usr/bin/afplay", str(work / "speech.aiff")])
    downloads(speech, 45, 200)
    player.kill()
    recall.quit()
    settings("large", PLAIN, False)
    recall = Recall("warm up with the larger model, doesn't count", "large")
    downloads(speech, 20, 80)
    recall.quit()


def answers(n, base):
    settings(base, PLAIN, False)
    for since in (None, "7d"):
        kind = f"{base} round {n} {'any time' if since is None else 'past week'}"
        recall = Recall(kind, base)
        session = Session(recall)
        for index, phrase in enumerate(WORDS if since is None else ["cobalt teapot", "marigold lantern", "walnut ladder"]):
            session.search(kind + (" first" if index == 0 else " next"), phrase, since)
        session.close()
        recall.quit()


def opening(n, base):
    settings(base, ALL, True)
    data = work / "now"
    run("/bin/rm", "-rf", data)
    run("/bin/cp", "-cR", work / base, data, limit=300)
    env = dict(os.environ, RECALL_DATA_DIR=str(data), RECALL_MODELS_DIR=str(work / "models"), RECALL_KEYCHAIN_SERVICE="invalid.recall.window.big", RECALL_TEST_HOOKS="1")
    env.pop("RECALL_CLOUD_JOB")
    zero = time.time()
    run("/usr/bin/open", "-n", "--env", "RECALL_CLOUD_JOB=1", "--stdout", work / "marks.log", work / "Marks.app", "--args", zero, limit=15)
    player = subprocess.Popen(["/usr/bin/afplay", str(work / "speech.aiff")])
    time.sleep(max(0, zero + 5 - time.time()))
    label = f"{base} opening {n}"
    launch = time.time()
    app = subprocess.Popen([str(APP / "Contents/MacOS/RecallApp")], env=env, stdin=subprocess.DEVNULL, stdout=open(work / "app.log", "a"), stderr=subprocess.STDOUT)
    threading.Thread(target=app.wait, daemon=True).start()
    say("LAUNCH", label, "at", round(launch - zero, 1), "s; all times below count from the first mark")
    last, lines, saved = None, {}, None
    while time.time() - zero < 55:
        try:
            status = json.loads((data / "app-status.json").read_text())
        except (OSError, ValueError):
            status = {}
        if status.get("pid") == app.pid:
            at = round(time.time() - zero, 1)
            if status.get("state") != last:
                last = status.get("state")
                say("SAYS", label, at, "s", last, status.get("message") or "")
            if status.get("lastSavedAt") and not saved:
                saved = at
                say("SAYS", label, at, "s first text saved")
            for line in status.get("sources") or []:
                name = line.split(":")[0]
                kind = re.sub(r"\d+", "#", line)[:110]
                if lines.get(name) != kind and re.search(r"(?i)audio|sound|visual|picture|screen text|transcri", line):
                    lines[name] = kind
                    say("LINE", label, at, "s", line[:170])
        time.sleep(0.05)
    run(APP / "Contents/MacOS/recall", "quit", limit=40, env=env)
    try:
        app.wait(40)
    except subprocess.TimeoutExpired:
        app.kill()
        bad.append(label + " did not quit")
    player.kill()
    run("/usr/bin/pkill", "-x", "Marks")
    log = work / "marks.log"
    say("MARKS", label, log.read_text().replace("\n", ", ")[-160:] if log.exists() else "the marks window never started")
    log.unlink(missing_ok=True)
    for line in run(work / "maker", data, "marks", zero, limit=60).splitlines():
        say(label, "|", line[:700])


warm()
plan = [(opening, 1, "short"), (answers, 1, "small"), (opening, 1, "small"), (answers, 1, "large"), (opening, 1, "large"), (opening, 2, "small"), (answers, 2, "small"), (opening, 2, "large"), (opening, 2, "short"), (opening, 3, "small"), (answers, 2, "large")]
for step, n, base in plan:
    if time.time() - start_all > limit - 90:
        say("STOPPED before", step.__name__, base, n)
        break
    try:
        step(n, base)
    except Exception as error:
        say("FAILED", step.__name__, base, n, repr(error)[:300])
        bad.append(f"{step.__name__} {base} {n}")
say("CRASHES", [p.name for p in (pathlib.Path.home() / "Library/Logs/DiagnosticReports").glob("*ecall*")])
say("NOT AS EXPECTED", len(bad), bad)
