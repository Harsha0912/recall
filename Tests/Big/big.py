import json, os, pathlib, re, select, subprocess, sys, threading, time

work, limit = pathlib.Path(sys.argv[1]), float(sys.argv[2])
rounds, full = int(sys.argv[3]), sys.argv[4] == "year"
APP, EYES = work / "Recall.app", work / "eyes"
began = start_all = time.time()
bad = []
FIRST = ["harbor violin", "copper sparrow", "ivory trombone"]
NEXT = ["cobalt teapot", "juniper kettle", "walnut ladder", "marigold lantern", "saffron bicycle"]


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


def busy_with(label, pid, seconds=3):
    out = work / "sample.txt"
    run("/usr/bin/sample", pid, seconds, "-mayDie", "-file", out, limit=60)
    try:
        lines = out.read_text(errors="replace").split("Total number in stack")[0].splitlines()
    except OSError:
        return say("BUSY", label, "no sample")
    seen = {}
    for line in lines:
        part = re.match(r"[\s+!:|]*(\d+)\s+(.+?)\s+\(in ([^)]+)\)", line)
        if part and re.search(r"ecall|SQLCipher|Accelerate|CoreML|libsystem_kernel|CommonCrypto|corecrypto", part[3]):
            name = f"{part[2][:90]} [{part[3][:18]}]"
            seen[name] = max(seen.get(name, 0), int(part[1]))
    for name, count in sorted(seen.items(), key=lambda item: -item[1])[:26]:
        say("BUSY", label, count, name)


def tree(pid):
    rows = [line.split(None, 3) for line in run("/bin/ps", "-axo", "pid=,ppid=,rss=,comm=").splitlines()]
    kids = [r for r in rows if len(r) == 4 and r[1] == str(pid)]
    return " ".join([f"app {footprint(pid)} MB"] + [f"{pathlib.Path(r[3]).name} {footprint(r[0])} MB" for r in kids])


class Recall:
    def __init__(self, name, sampled=False):
        self.data = work / "now"
        run("/bin/rm", "-rf", self.data)
        run("/bin/cp", "-cR", work / "base", self.data, limit=300)
        self.env = dict(os.environ, RECALL_DATA_DIR=str(self.data), RECALL_MODELS_DIR=str(work / "models"), RECALL_KEYCHAIN_SERVICE="invalid.recall.window.big", RECALL_TEST_HOOKS="1")
        self.env.pop("RECALL_CLOUD_JOB")
        start = time.monotonic()
        self.process = subprocess.Popen([str(APP / "Contents/MacOS/RecallApp")], env=self.env, stdin=subprocess.DEVNULL, stdout=open(work / "app.log", "a"), stderr=subprocess.STDOUT)
        threading.Thread(target=self.process.wait, daemon=True).start()
        last, seen, looked = None, [], False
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
            if sampled and not looked and time.monotonic() - start > 2.5:
                looked = True
                busy_with("opening", self.process.pid, 2)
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


def typed(recall, label, words, there=True):
    found = recall.eyes("type", words, "45")
    has = lambda rows: next((i + 1 for i, row in enumerate(rows) if words in row.lower()), None)
    right = next((s["ms"] for s in found.get("steps", []) if has(s["rows"])), None)
    at = has(found.get("rows", []))
    say("QUICK", label, "|", words, "| right after", right, "ms, place", at, "| all after", found.get("done_ms"), "ms,", found.get("count"), "rows,", found.get("way"), "busy at the end" if found.get("busy") else "", found.get("error", ""), "timed out" if found.get("timed_out") else "")
    if there is not None and (at is not None) != there:
        bad.append(f"quick {label} {words} {'missing' if there else 'should not be there'}")
    if not recall.process.poll() is None:
        bad.append("the app died")
    return found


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


def one(n):
    name = f"round {n}"
    first, others = FIRST[(n - 1) % 3], NEXT[:]
    recall = Recall(name + " quick")
    opened = recall.eyes("open")
    say("PANEL", name, opened.get("ms"), "ms", opened.get("how"), "keyboard", opened.get("keyboard"))
    typed(recall, name + " first", first)
    for words in others:
        typed(recall, name + " next", words)
    typed(recall, name + " common word", "qumi", None)
    typed(recall, name + " two letters", "lo", None)
    if n == 1:
        run("/usr/sbin/screencapture", "-x", work / "search.png", limit=15)
    chosen = recall.eyes("period", "Past week")
    say("PERIOD", name, chosen.get("label"), chosen.get("error", ""))
    if full:
        typed(recall, name + " past week", "cobalt teapot")
        typed(recall, name + " past week", "marigold lantern")
        typed(recall, name + " past week, older", "copper sparrow", False)
    say("MEMORY", name, tree(recall.process.pid))
    recall.quit()
    for since in (None, "7d"):
        kind = f"{name} {'any time' if since is None else 'past week'}"
        recall = Recall(kind + " ai")
        session = Session(recall)
        words = [first] + others if since is None else ["cobalt teapot", "marigold lantern", "walnut ladder"]
        for index, phrase in enumerate(words):
            session.search(kind + (" first" if index == 0 else " next"), phrase, since)
        if since and full:
            session.search(kind + " older", "copper sparrow", since, False)
        session.close()
        again = Session(recall)
        again.search(kind + " second connection", words[1], since)
        if n == rounds:
            watch = threading.Timer(0.4, busy_with, (kind, again.process.pid, 2))
            watch.start()
            again.search(kind + " while sampled, doesn't count", words[2], since)
            watch.join()
        again.close()
        recall.quit()


def models():
    recall = Recall("warm up, downloads the search model")
    size, same, start = -1, 0, time.time()
    while time.time() - start < 300 and same < 4:
        now = sum(f.stat().st_size for f in (work / "models").rglob("*") if f.is_file())
        same = same + 1 if now == size and now > 20_000_000 else 0
        size = now
        time.sleep(5)
    say("MODELS", round(size / 1e6), "MB after", round(time.time() - start), "s", sorted(p.name for p in (work / "models").iterdir())[:6])
    if size < 20_000_000:
        bad.append("no search model")
    recall.quit()


models()
began = time.time()
limit -= time.time() - start_all
for n in range(1, rounds + 1):
    if n > 1 and time.time() - began + (time.time() - began) / (n - 1) > limit:
        say("STOPPED before round", n)
        bad.append("not every round ran")
        break
    one(n)
crashes = [p.name for p in (pathlib.Path.home() / "Library/Logs/DiagnosticReports").glob("*ecall*")]
say("CRASHES", crashes)
extra = Recall("while sampled, doesn't count", True)
extra.quit()
say("NOT AS EXPECTED", len(bad), bad)
