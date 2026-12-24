import base64, json, os, pathlib, plistlib, signal, subprocess, sys, time, urllib.error, urllib.request
P = pathlib.Path(__file__).resolve().parent
H = pathlib.Path.home()
T = H / ".made-up-tailscale"
CLAUDE = H / "Library/Application Support/Claude/claude_desktop_config.json"
CODEX = H / ".codex/config.toml"
HOST = "test-mac.made-up.ts.net"
ORIGINAL = {"theme": "dark", "mcpServers": {"other": {"command": "/bin/echo", "args": ["hi"]}}}
what, rest = sys.argv[1], sys.argv[2:]

def codex(*a):
    exe = H / ".local/bin/codex"
    return json.loads(subprocess.run([str(exe), "mcp", "list", "--json"], capture_output=True, text=True, timeout=20).stdout)

def entry(app):
    if app == "claude":
        c = json.loads(CLAUDE.read_text())
        r = c["mcpServers"].get("recall")
        kept = c.get("theme") == "dark" and c["mcpServers"].get("other") == ORIGINAL["mcpServers"]["other"]
        return r and (r["command"], r["args"], r.get("env") or {}), kept
    l = codex()
    r = next((s["transport"] for s in l if s["name"] == "recall"), None)
    kept = any(s["name"] == "other" for s in l) and "made up comment" in CODEX.read_text()
    return r and (r["command"], r["args"], r.get("env") or {}), kept

def local(command, args, env, name, *calls):
    p = subprocess.Popen([command, *args], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, env={**os.environ, **env})
    def go(i, method, params):
        p.stdin.write(json.dumps({"jsonrpc": "2.0", "id": i, "method": method, "params": params}) + "\n"); p.stdin.flush()
        while True:
            line = p.stdout.readline()
            if not line: return {"error": "ended"}
            m = json.loads(line)
            if m.get("id") == i: return m
    first = go(1, "initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": name, "version": "1"}})
    p.stdin.write('{"jsonrpc":"2.0","method":"notifications/initialized"}\n'); p.stdin.flush()
    return p, go, first

def port():
    return json.loads((T / "routes.json").read_text())["port"]

def remote(body, key=None, host=HOST + ":8443", session=None, extra=None):
    h = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream", "Host": host, **(extra or {})}
    if key: h["Authorization"] = key
    if session: h["Mcp-Session-Id"] = session
    r = urllib.request.Request(f"http://127.0.0.1:{port()}/mcp", json.dumps(body).encode(), h)
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    try:
        with opener.open(r, timeout=40) as a:
            t = a.read().decode(); return a.status, (json.loads(t) if t else None), a.headers.get("Mcp-Session-Id")
    except urllib.error.HTTPError as e: return e.code, None, None

INIT = {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "made-up-client", "version": "1"}}}
def start():
    code, reply, session = remote(INIT, os.environ["RC_KEY"])
    if code != 200: return code, None
    remote({"jsonrpc": "2.0", "method": "notifications/initialized"}, os.environ["RC_KEY"], session=session)
    return code, session
def tool(session, name, args):
    return remote({"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": name, "arguments": args}}, os.environ["RC_KEY"], session=session)

if what == "seed":
    CLAUDE.parent.mkdir(parents=True, exist_ok=True); CLAUDE.write_text(json.dumps(ORIGINAL, indent=2))
    CODEX.parent.mkdir(parents=True, exist_ok=True); CODEX.write_text('# made up comment\n[mcp_servers.other]\ncommand = "/bin/echo"\nargs = ["hi"]\n')
    a = pathlib.Path("/Applications/Claude.app/Contents/MacOS"); a.mkdir(parents=True); (a / "Claude").write_text("#!/bin/sh\nexit 0\n"); (a / "Claude").chmod(0o755)
    print("seeded")
elif what == "entry":
    if rest[0] == "claude" and CLAUDE.read_text().startswith("{ broken"): print("still broken"); sys.exit()
    e, kept = entry(rest[0]); print("recall added" if e else "no recall", "others kept" if kept else "OTHERS LOST", sep=", "); print(e[1] if e else "")
elif what == "break": CLAUDE.write_text("{ broken settings"); print("broken")
elif what == "own": CLAUDE.write_text(json.dumps({**ORIGINAL, "mcpServers": {**ORIGINAL["mcpServers"], "recall": {"command": "/bin/echo", "args": ["mine"]}}})); print("own")
elif what == "local":
    e, _ = entry(rest[0])
    p, go, first = local(*e, {"claude": "claude-ai", "codex": "codex-mcp-client"}[rest[0]])
    tools = [t["name"] for t in go(2, "tools/list", {})["result"]["tools"]]
    r = go(3, "tools/call", {"name": "search", "arguments": {"q": rest[1]}}); s = json.dumps(r)
    p.stdin.close(); p.wait(10)
    print("FOUND" if "leaves at noon" in s else "NOT FOUND", len(tools), "tools", s[:300])
elif what == "hold":
    b = os.environ["RECALL_CLI"]
    p, go, first = local(b, ["mcp", "--data-dir", os.environ["RECALL_FOLDER"]], {}, "made-up-client")
    ok = "result" in first; t = time.time()
    try: p.wait(70); print("ENDED BY RECALL" if ok else "never started", p.returncode, round(time.time() - t, 1), "s")
    except subprocess.TimeoutExpired: p.kill(); print("STILL OPEN after 70 s", ok)
elif what == "tailscale":
    T.mkdir(exist_ok=True); (T / "state").write_text(rest[0])
    a = pathlib.Path("/Applications/Tailscale.app/Contents/MacOS")
    if not a.exists():
        a.mkdir(parents=True); (a / "Tailscale").write_bytes((P / "tailscale.py").read_bytes()); (a / "Tailscale").chmod(0o755)
    print("made-up Tailscale", rest[0], subprocess.run([str(a / "Tailscale"), "status", "--json"], capture_output=True, text=True).stdout[:80])
elif what == "calibrate":
    build = subprocess.run(["/usr/sbin/sysctl", "-n", "kern.osversion"], capture_output=True, text=True).stdout.strip()
    (pathlib.Path(rest[0]) / "lock-check.json").write_text(json.dumps({"build": build, "learnedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())})); print("calibrated", build)
elif what == "remote":
    try:
        code, s = start()
        if code != 200: print("REFUSED", code); sys.exit()
        r = tool(s, "search", {"q": rest[0]}); t = json.dumps(r[1]); print("FOUND" if "leaves at noon" in t else "NOT FOUND", r[0], t[:300])
    except Exception as e: print("REFUSED no connection", type(e).__name__)
elif what == "tools":
    c, s = start(); r = remote({"jsonrpc": "2.0", "id": 3, "method": "tools/list", "params": {}}, os.environ["RC_KEY"], session=s)
    n = [t["name"] for t in r[1]["result"]["tools"]]; print("picture tool" if "get_screen_image" in n else "no picture tool", len(n), "tools")
elif what == "refuse":
    k = os.environ["RC_KEY"]; wrong = "Bearer " + base64.b64encode(bytes(32)).decode()
    got = {"no key": remote(INIT)[0], "wrong key": remote(INIT, wrong)[0], "other address": remote(INIT, k, host="127.0.0.1:%d" % port())[0], "other name": remote(INIT, k, host="evil.example")[0], "web page": remote(INIT, k, extra={"Origin": "https://example.com"})[0]}
    print("ALL REFUSED" if all(c in (401, 403) for c in got.values()) else "SOMETHING ANSWERED", got)
elif what == "dead":
    run = subprocess.run(["/bin/ps", "-axo", "command"], capture_output=True, text=True).stdout
    route = (T / "routes.json").exists(); left = "funnel --https=8443" in run
    try: old = json.loads((T / "last.json").read_text())["port"]; import socket; socket.create_connection(("127.0.0.1", old), 2).close(); opened = True
    except OSError: opened = False
    print("GONE" if not (route or left or opened) else "STILL THERE", {"route": route, "tailscale": left, "port open": opened})
elif what == "picture":
    c, s = start()
    if c != 200: print("REFUSED", c); sys.exit()
    log = []
    z = lambda ago: time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - ago))
    for q in ({"at": z(6)}, {"since": z(50), "until": z(4), "endpoints": True}, {"since": z(110), "until": z(55), "endpoints": True}, {"since": z(230), "until": z(175), "endpoints": True}):
        r = tool(s, "get_screen_image", q); t = json.dumps(r[1]); log.append(f"{list(q)} {t[:160]}")
        if "Unavailable" not in t: break
    since = time.time()
    while time.time() - since < 50:
        content = r[1]["result"]["content"]; note = " ".join(x.get("text", "") for x in content); image = [x for x in content if x["type"] == "image"]
        log.append(note[:230])
        if image: raw = base64.b64decode(image[0]["data"]); pathlib.Path(rest[0]).write_bytes(raw); print("PICTURE", len(raw), "bytes", image[0]["mimeType"], note[:200]); sys.exit()
        if "awaiting" not in note: break
        try: ask = json.loads(content[0]["text"])
        except ValueError: ask = {}
        ask = ask.get("request") or __import__("re").search(r"[0-9A-Fa-f-]{36}", json.dumps(r[1]))[0]
        r = tool(s, "get_screen_image", {"request": ask})
    print("NO IMAGE", len(log), "calls", log)
