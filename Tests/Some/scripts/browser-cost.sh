#!/bin/bash
set -uo pipefail
[ "${GITHUB_ACTIONS:-}" = true ] || { echo "Only on a Mac of GitHub."; exit 1; }
here=$(mktemp -d)
cat > "$here/run.py" <<'PYTHON_FILE'
import json, os, pathlib, re, shutil, signal, statistics, subprocess, sys, time, urllib.request
here = pathlib.Path(__file__).resolve().parent
work = pathlib.Path(os.environ["RUNNER_TEMP"]) / "browser-cost"
work.mkdir(parents=True, exist_ok=True)
chrome = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
if not os.path.exists(chrome):
    print("RESULT no Chrome here"); sys.exit(9)
ax = work / "ax"
subprocess.run(["swiftc", "-O", str(here / "ax.swift"), "-o", str(ax)], check=True)
TABS, PORT = 12, 9333

def page(kind, number):
    rows = {"article": 400, "table": 1500, "chat": 600}[kind]
    if kind == "table":
        body = "<table>" + "".join(f"<tr><td><a href='#'>row {i}</a></td><td>made up {i * 7}</td><td><button>open</button></td></tr>" for i in range(rows)) + "</table>"
    else:
        body = "<div id=list>" + "".join(f"<p><b>part {i}</b> plain made up words about nothing at all, number {i * 13}, with <a href='#'>a link</a> and more words</p>" for i in range(rows)) + "</div>"
    script = """
    const list = document.getElementById('list') || document.body;
    let n = 0;
    const busy = () => performance.now() < 200000;
    if (KIND === 'chat') setInterval(() => { if (!busy()) return; const p = document.createElement('p'); p.textContent = 'new line ' + (n++); list.append(p); list.firstElementChild.remove(); }, 500);
    window.job = () => { const t = performance.now(); for (let r = 0; r < 20; r++) { const d = document.createElement('div'); for (let i = 0; i < 200; i++) { const p = document.createElement('p'); p.innerHTML = '<a href=#>word ' + i + '</a> text'; d.append(p); } document.body.append(d); d.offsetHeight; d.remove(); document.body.offsetHeight; } return performance.now() - t; };
    let times = [];
    if (KIND === 'chat' && NUMBER === 0) setInterval(() => { if (!busy()) return; requestAnimationFrame(() => { times.push(job()); document.title = 'JOB ' + times.slice(-15).map(x => x.toFixed(1)).join(' '); }); }, 2000);
    """.replace("KIND", json.dumps(kind)).replace("NUMBER", str(number))
    path = work / f"{kind}-{number}.html"
    path.write_text(f"<!doctype html><meta charset=utf-8><title>{kind} {number}</title><h1>Made up {kind} {number}</h1>{body}<script>{script}</script>")
    return path.as_uri()

def family(root):
    rows = [l.split(None, 2) for l in subprocess.run(["ps", "-Ao", "pid=,ppid=,comm="], capture_output=True, text=True).stdout.splitlines()]
    mine, grew = {root}, True
    while grew:
        more = {int(p) for p, q, _ in rows if int(q) in mine} - mine
        mine |= more; grew = bool(more)
    return mine

def seconds(clock):
    days, _, rest = clock.rpartition("-")
    total = 0.0
    for part in rest.split(":"): total = total * 60 + float(part)
    return total + 86400 * int(days or 0)

def cpu(pids):
    out = subprocess.run(["ps", "-o", "pid=,time=", "-p", ",".join(map(str, pids))], capture_output=True, text=True).stdout
    return {int(l.split()[0]): seconds(l.split()[1]) for l in out.splitlines()}

def memory(pids):
    out = subprocess.run(["top", "-l", "1", "-stats", "pid,mem", "-n", "2000"], capture_output=True, text=True).stdout
    unit = {"K": 1 / 1024, "M": 1, "G": 1024, "B": 1 / 1048576}
    total = 0.0
    for l in out.splitlines():
        m = re.match(r"\s*(\d+)\*?\s+([\d.]+)([KMGB])", l)
        if m and int(m[1]) in pids: total += float(m[2]) * unit[m[3]]
    return total

def tabs():
    return json.load(urllib.request.urlopen(f"http://127.0.0.1:{PORT}/json/list", timeout=10))

def look(root, until, reading=None):
    a = family(root); one = cpu(a); began = time.monotonic()
    while time.monotonic() < until:
        if reading: subprocess.run([ax, "read", str(root)], capture_output=True)
        time.sleep(max(0, min(2, until - time.monotonic())))
    b = family(root); two = cpu(b); wait = time.monotonic() - began
    used = sum(v - one.get(k, 0) for k, v in two.items())
    job = next((t["title"] for t in tabs() if t.get("title", "").startswith("JOB ")), "JOB nan")
    times = [float(x) for x in job.split()[1:]]
    return dict(mb=round(memory(b)), cpu=round(100 * used / wait, 2), job=round(statistics.median(times), 1), processes=len(b))

def run(name, switched):
    profile = work / f"profile-{name}"
    shutil.rmtree(profile, ignore_errors=True)
    kinds = ["chat"] + ["article", "table", "chat"] * 4
    urls = [page(k, i) for i, k in enumerate(kinds[:TABS])]
    log = open(work / f"{name}.log", "w")
    p = subprocess.Popen([chrome, f"--user-data-dir={profile}", f"--remote-debugging-port={PORT}", "--no-first-run", "--no-default-browser-check", "--disable-sync", "--disable-background-networking", "--disable-component-update", "--use-mock-keychain", "--password-store=basic", "--disable-extensions", *urls], stdout=log, stderr=log)
    began = time.monotonic()
    def at(second): time.sleep(max(0, began + second - time.monotonic()))
    def switch(*words): return subprocess.run([ax, *words, str(p.pid)], capture_output=True, text=True).stdout.strip()
    try:
        at(40)
        open_pages = [t for t in tabs() if t.get("type") == "page"]
        for t in open_pages:
            urllib.request.urlopen(f"http://127.0.0.1:{PORT}/json/activate/{t['id']}", timeout=10).read(); time.sleep(1)
        first = next(t for t in open_pages if "chat-0" in t.get("url", ""))
        urllib.request.urlopen(f"http://127.0.0.1:{PORT}/json/activate/{first['id']}", timeout=10).read()
        at(70)
        parts = [("busy, before", look(p.pid, began + 100))]
        if switched: print("  ", switch("on"), "|", switch("read"), flush=True)
        at(130)
        parts.append(("busy, switch on" if switched else "busy, later", look(p.pid, began + 160)))
        parts.append(("busy, read every 2 s" if switched else "busy, last", look(p.pid, began + 200, reading=switched)))
        at(225)
        parts.append(("IDLE", look(p.pid, began + 375)))
        if switched:
            print("  ", switch("off"), flush=True)
            at(405)
            parts.append(("idle, switched off", look(p.pid, began + 445)))
        for part, r in parts:
            print(f"RESULT {name} {'switch' if switched else 'plain'} | {part} | memory {r['mb']} MB | processor {r['cpu']}% | page job {r['job']} ms | processes {r['processes']}", flush=True)
    finally:
        p.send_signal(signal.SIGTERM)
        try: p.wait(20)
        except subprocess.TimeoutExpired: p.kill()
        time.sleep(3); shutil.rmtree(profile, ignore_errors=True)

print("MACOS", subprocess.run(["sw_vers", "-productVersion"], capture_output=True, text=True).stdout.strip(), "CPUS", os.cpu_count(), subprocess.run([chrome, "--version"], capture_output=True, text=True).stdout.strip(), flush=True)
check = subprocess.run([ax, "on", str(os.getpid())], capture_output=True, text=True)
if check.returncode == 9: print("RESULT no accessibility access"); sys.exit(9)
for i, switched in enumerate([True, False, True, False]): run(f"r{i + 1}", switched)
print("BROWSER COST FINISHED")
PYTHON_FILE
cat > "$here/ax.swift" <<'SWIFT_FILE'
import AppKit
import ApplicationServices

func text(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

guard AXIsProcessTrusted() else {
    print("AX no access")
    exit(9)
}
guard CommandLine.arguments.count == 3, let pid = Int32(CommandLine.arguments[2]) else { exit(2) }
let mode = CommandLine.arguments[1]
let app = AXUIElementCreateApplication(pid)
AXUIElementSetMessagingTimeout(app, 1)
switch mode {
case "on", "off":
    let value = mode == "on" ? kCFBooleanTrue! : kCFBooleanFalse!
    let manual = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, value)
    let enhanced = AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, value)
    print("AX \(mode) manual \(manual.rawValue) enhanced \(enhanced.rawValue)")
case "read":
    let began = CACurrentMediaTime()
    var waiting: [AXUIElement] = (text(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
    var count = 0
    var characters = 0
    while let next = waiting.popLast(), count < 4_000, CACurrentMediaTime() - began < 0.5 {
        count += 1
        if let value = text(next, kAXValueAttribute) as? String { characters += value.count }
        if let children = text(next, kAXChildrenAttribute) as? [AXUIElement] { waiting += children }
    }
    print(
        "AX read elements \(count) characters \(characters)",
        String(format: "ms %.0f", (CACurrentMediaTime() - began) * 1_000)
    )
default:
    exit(2)
}
SWIFT_FILE
perl -e 'alarm shift; exec @ARGV' 2700 python3 -I "$here/run.py"; code=$?
echo "EXIT $code LOAD $(sysctl -n vm.loadavg)"
echo "CHECKS: 1 ran, $((code != 0)) failed"
exit $code
