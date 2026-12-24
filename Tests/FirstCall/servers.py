import collections, json, os, pathlib, pty, re, subprocess, sys, threading, time

work, app = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
data, models, hands = work / "data", work / "models", str(work / "hands")
env = {k: v for k, v in os.environ.items() if not re.match(r"(HF_|HUGGING|RECALL_|GITHUB_|ACTIONS_|RUNNER_)", k)}
env.update(RECALL_DATA_DIR=str(data), RECALL_MODELS_DIR=str(models), RECALL_KEYCHAIN_SERVICE=f"firsttest.{os.getpid()}")
OURS = re.compile(r"Recall|recall|Updater|Autoupdate|Downloader|nsurlsessiond")
lock = threading.Lock()
names = collections.defaultdict(set)
asked = collections.OrderedDict()
hellos = {}
rows, links, ran = {}, {}, {}
looks = 0
began = time.time()


def say(*parts):
    print(*parts, flush=True)


def minute():
    return round((time.time() - began) / 60, 1)


def dns(pipe):
    for line in pipe:
        found = re.search(r"q: (\S+)\? (\S+?)\.? ", line)
        if not found:
            continue
        name = found.group(2).lower()
        with lock:
            asked.setdefault(name, minute())
            for ip in re.findall(r" A (\d+\.\d+\.\d+\.\d+)", line) + re.findall(r" AAAA ([0-9a-f:]+)", line):
                names[ip].add(name)


def hello(pipe):
    where, raw = None, ""

    def done():
        if not where:
            return
        body = bytes.fromhex(raw[: len(raw) // 2 * 2])
        for at in re.finditer(rb"\x00\x00(..)(..)\x00(..)", body, re.S):
            size = [int.from_bytes(part, "big") for part in at.groups()]
            if size[0] == size[1] + 2 and size[1] == size[2] + 3 and 3 < size[2] < 200:
                name = body[at.end(): at.end() + size[2]]
                if re.fullmatch(rb"[A-Za-z0-9.-]+", name):
                    with lock:
                        hellos.setdefault((where, name.decode().lower()), minute())

    for line in pipe:
        if line.startswith((" ", "\t")):
            raw += "".join(re.findall(r"\b[0-9a-f]{2,4}\b", line.split(":", 1)[1]))
        else:
            done()
            found = re.search(r" > (\S+)\.443:", line)
            where, raw = found.group(1) if found else None, ""


def count(pipe):
    global looks
    now = None
    for line in pipe:
        cells = line.strip().split(",")
        if line.startswith(",bytes_in"):
            looks += 1
            now = None
        elif len(cells) > 2 and cells[1].isdigit() and cells[2].isdigit():
            pair = int(cells[1]), int(cells[2])
            with lock:
                if "<->" in cells[0]:
                    if now:
                        far = cells[0].split("<->")[1]
                        ip, port = re.match(r"(.*)[.:](\w+|\*)$", far).groups() if re.search(r"[.:]\w+$", far) else (far, "?")
                        key = now, cells[0]
                        old = links.get(key, (0, 0, ip, port, minute()))
                        links[key] = max(old[0], pair[0]), max(old[1], pair[1]), ip, port, old[4]
                else:
                    now = cells[0]
                    old = rows.get(now, (0, 0))
                    rows[now] = max(old[0], pair[0]), max(old[1], pair[1])


def people():
    while True:
        out = subprocess.run(["/bin/ps", "-Axo", "pid=,ppid=,args="], capture_output=True, text=True).stdout
        for line in out.splitlines():
            pid, parent, args = line.split(None, 2)
            if args.startswith(str(app)):
                with lock:
                    if pid not in ran:
                        ran[pid] = args.replace(str(app), "Recall.app")[:140]
                        say("PROGRAM", pid, "parent", parent, "minute", minute(), ran[pid])
        time.sleep(1)


def named(ip):
    known = sorted(names.get(ip, ())) or ["no lookup seen"]
    greeted = sorted({name for (to, name) in hellos if to == ip})
    return "+".join(known) + (" (greeted as " + "+".join(greeted) + ")" if greeted else "")


def table():
    with lock:
        result = collections.defaultdict(lambda: [0, 0, 999, 0])
        for (who, _), (got, sent, ip, port, first) in links.items():
            if OURS.match(who):
                cell = result[who, named(ip) + ":" + port]
                cell[0] += got
                cell[1] += sent
                cell[2] = min(cell[2], first)
                cell[3] += 1
        whole = {who: pair for who, pair in rows.items() if OURS.match(who)}
    return result, whole


last = {}


def report(label):
    result, whole = table()
    say(f"MINUTE {minute()} {label} looks {looks}", "rows for Recall", len(whole))
    for who, (got, sent) in sorted(whole.items()):
        before = last.get(who, (0, 0))
        if (got, sent) != before:
            say(f"  BYTES {who} in +{got - before[0]} out +{sent - before[1]} total in {got} out {sent}")
        last[who] = got, sent
    for key, cell in sorted(result.items()):
        if last.get(key) != cell:
            say(f"  SERVER {key[0]} {key[1]} in {cell[0]} out {cell[1]} connections {cell[3]} first seen minute {cell[2]}")
        last[key] = list(cell)


def stay(minutes, label, process):
    end = time.time() + minutes * 60
    while time.time() < end:
        time.sleep(max(0, min(60, end - time.time())))
        report(label)
        state = status()
        say("  STATE", state.get("state"), "models", sum(f.stat().st_size for f in models.rglob("*") if f.is_file()), "alive", process.poll() is None)
        if process.poll() is not None:
            raise SystemExit("RECALL ENDED BY ITSELF")
        if question():
            raise SystemExit("MACOS ASKS SOMETHING, nobody answers it, stopping")


def status():
    try:
        return json.loads((data / "app-status.json").read_text())
    except (OSError, ValueError):
        return {}


def sources():
    for line in status().get("sources") or []:
        if re.search("audio|sound|speech|transcri|clip|search|model", line, re.I):
            say("  LINE", line.replace("\n", " ")[:260])


def question():
    shown = subprocess.run([hands, "windows"], capture_output=True, text=True, timeout=60).stdout
    asking = sorted(set(re.findall("UserNotificationCenter|UniversalAccessAuthWarn|SecurityAgent|CoreServicesUIAgent", shown)))
    if asking:
        say("QUESTION FROM", asking)
    return bool(asking)


def command(*parts):
    done = subprocess.run([str(app / "Contents/MacOS/recall"), *parts], env=env, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=90)
    return (done.stdout + done.stderr).strip().replace("\n", " | ")[:300]


def tool(*parts):
    return subprocess.Popen(parts, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, bufsize=1, errors="replace").stdout


def screen(*parts):
    ours, theirs = pty.openpty()
    subprocess.Popen(parts, stdin=subprocess.DEVNULL, stdout=theirs, stderr=subprocess.DEVNULL)
    os.close(theirs)
    return os.fdopen(ours, "r", errors="replace")


card = re.search(r"interface: (\S+)", subprocess.run(["/sbin/route", "-n", "get", "default"], capture_output=True, text=True).stdout).group(1)
start = "(tcp[((tcp[12] & 0xf0) >> 2)] = 0x16) and (tcp[((tcp[12] & 0xf0) >> 2) + 5] = 0x01)"
subprocess.run(["/usr/bin/sudo", "-n", "/usr/bin/dscacheutil", "-flushcache"])
subprocess.run(["/usr/bin/sudo", "-n", "/usr/bin/killall", "-HUP", "mDNSResponder"])
for task, parts in (
    (dns, ("/usr/bin/sudo", "-n", "/usr/sbin/tcpdump", "-l", "-n", "-vv", "-s", "0", "-i", card, "port 53")),
    (hello, ("/usr/bin/sudo", "-n", "/usr/sbin/tcpdump", "-l", "-n", "-x", "-s", "0", "-i", card, "tcp dst port 443 and " + start)),
    (count, ("/usr/bin/nettop", "-L", "0", "-s", "2", "-x", "-n", "-t", "external", "-J", "bytes_in,bytes_out")),
):
    threading.Thread(target=task, args=((screen if task is count else tool)(*parts),), daemon=True).start()
threading.Thread(target=people, daemon=True).start()
time.sleep(8)
subprocess.run(["/usr/bin/curl", "-sL", "--limit-rate", "60k", "-m", "20", "-o", "/dev/null", "https://raw.githubusercontent.com/swiftlang/swift/main/CHANGELOG.md"])
time.sleep(5)
with lock:
    proof = [(who, named(cell[2]), cell[0], cell[1]) for (who, _), cell in links.items() if who.startswith("curl")]
say("PROOF of the counter with curl", proof, "looks", looks, "names seen", len(asked), "greetings", len(hellos))
if not proof or "raw.githubusercontent.com" not in str(proof):
    say("ROWS", rows, "NAMES", list(asked), "GREETINGS", list(hellos))
    raise SystemExit("THE COUNTER DOES NOT WORK, stopping")
say("ACCESS", subprocess.run([hands, "access"], capture_output=True, text=True, env=dict(env, RECALL_CLOUD_JOB="1")).stdout.strip())
env_hands = dict(env, RECALL_CLOUD_JOB="1")
if question():
    raise SystemExit("A question was open before Recall started, stopping")
began = time.time()
say("RECALL OPENS", time.strftime("%H:%M:%S"), "model files before", len([f for f in models.rglob("*") if f.is_file()]))
process = subprocess.Popen([str(app / "Contents/MacOS/RecallApp")], env=env, stdin=subprocess.DEVNULL, stdout=open(work / "app.log", "a"), stderr=subprocess.STDOUT)
time.sleep(10)
for title in ("Start recording", "Done"):
    say(" ", subprocess.run([hands, "press", str(process.pid), title], capture_output=True, text=True, env=env_hands).stdout.strip())
    time.sleep(3)
for _ in range(60):
    if status().get("state") == "recording":
        break
    time.sleep(1)
say("RECORDING", status().get("state"), str(status().get("message"))[:200])
if status().get("state") != "recording" or question():
    sources()
    raise SystemExit("NOT RECORDING")
try:
    stay(10, "quiet", process)
    sources()
    say("CALL MODE", command("call-mode", "on"))
    say("CALL OPENS minute", minute())
    subprocess.run(["/usr/bin/open", str(work / "Call.app")])
    stay(5, "call", process)
    sources()
    subprocess.run(["/usr/bin/pkill", "-x", "Call"])
    say("CALL CLOSED minute", minute(), command("call-mode", "off"))
    stay(10, "after the call", process)
    sources()
finally:
    say("QUIT", command("quit") if process.poll() is None else process.returncode)
    time.sleep(6)
    report("END")
    say("MODEL FILES")
    sizes = collections.Counter()
    for file in models.rglob("*"):
        if file.is_file():
            sizes["/".join(file.relative_to(models).parts[:3])] += file.stat().st_size
    for name, size in sorted(sizes.items()):
        say("  ", size, name)
    with lock:
        say("NAMES ASKED BY THE WHOLE MAC, minute first asked")
        for name, at in asked.items():
            say("  ", at, name)
        say("GREETINGS OF THE WHOLE MAC")
        for (ip, name), at in hellos.items():
            say("  ", at, name, ip)
        say("ALL PROGRAMS WITH OUTSIDE BYTES", {who: pair for who, pair in sorted(rows.items()) if sum(pair)})
