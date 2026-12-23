import json, os, re, subprocess, sys, threading
exe, tool, args = sys.argv[1], sys.argv[2], json.loads(sys.argv[3])
env = dict(os.environ)
if len(sys.argv) > 4: env["RECALL_DATA_DIR"] = sys.argv[4]
p = subprocess.Popen([exe, "mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env)
threading.Timer(30, p.kill).start()
n = 0
def ask(method, params):
    global n
    n += 1
    p.stdin.write(json.dumps({"jsonrpc": "2.0", "id": n, "method": method, "params": params}) + "\n"); p.stdin.flush()
    while True:
        line = p.stdout.readline()
        if not line: print("NO ANSWER", p.stderr.read()[-300:]); os._exit(1)
        m = json.loads(line)
        if m.get("id") == n: return m
def call(name, a):
    m = ask("tools/call", {"name": name, "arguments": a}); r = m.get("result") or {}
    t = " ".join(c.get("text", "") for c in r.get("content", []))
    return ("ERROR " if r.get("isError") or "error" in m else "ANSWER ") + (t or json.dumps(m)[:300])
ask("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "walk", "version": "1"}})
p.stdin.write('{"jsonrpc":"2.0","method":"notifications/initialized"}\n'); p.stdin.flush()
if tool == "list": print("ANSWER", " ".join(t["name"] for t in ask("tools/list", {})["result"]["tools"]))
elif tool == "same-moment":
    said = call("get_transcript", {"since": "30d", "limit": 5}); times = re.findall(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?Z", said)
    if not times: print("SAME no speech", said[:300])
    else:
        from datetime import datetime, timedelta
        t = datetime.strptime(times[0][:19], "%Y-%m-%dT%H:%M:%S"); f = lambda d: d.strftime("%Y-%m-%dT%H:%M:%SZ")
        both = call("get_timeline", {"since": f(t - timedelta(seconds=60)), "until": f(t + timedelta(seconds=60)), "limit": 60}); low = both.lower()
        print("SAME", "yes" if ("audio" in low or "speech" in low) and ("screen" in low or "appname" in low) else "no", times[0], "SAID", said[:160], "BOTH", both[:260])
else: print(call(tool, args))
sys.stdout.flush(); os._exit(0)
