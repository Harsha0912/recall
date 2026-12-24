#!/usr/bin/python3 -I
import json, os, pathlib, signal, sys, time
T = pathlib.Path(os.environ["HOME"]) / ".made-up-tailscale"
state = (T / "state").read_text().strip()
name = "test-mac.made-up.ts.net"
a = sys.argv[1:]
if a[:1] == ["status"]:
    caps = [] if state == "nofunnel" else ["https", "funnel", "https://tailscale.com/cap/funnel-ports?ports=443,8443,10000"]
    print(json.dumps({"BackendState": "Stopped" if state == "offline" else "Running", "Self": {"Online": state != "offline", "DNSName": name + ".", "CapMap": {c: None for c in caps}}, "CertDomains": [name]}))
elif a[:2] == ["serve", "status"]:
    f = T / "routes.json"
    print(json.dumps(json.loads(f.read_text())["map"]) if f.exists() else "{}")
elif a[:2] == ["funnel", "--https=8443"]:
    target = a[2]; f = T / "routes.json"; port = int(target.rsplit(":", 1)[1])
    rule = {"TCP": {"8443": {"HTTPS": True}}, "Web": {name + ":8443": {"Handlers": {"/": {"Proxy": target}}}}, "AllowFunnel": {name + ":8443": True}}
    (T / "last.json").write_text(json.dumps({"port": port})); f.write_text(json.dumps({"port": port, "map": {"Foreground": {"session-1": rule}}}))
    def end(*_): f.unlink(missing_ok=True); os._exit(0)
    for s in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP): signal.signal(s, end)
    while True: time.sleep(0.2)
else: sys.exit(1)
