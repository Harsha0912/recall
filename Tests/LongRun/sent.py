import collections, pathlib, queue, re, subprocess, sys, threading, time

log = pathlib.Path(sys.argv[1])
every = float(sys.argv[2]) if len(sys.argv) > 2 else 1800
names = re.compile(sys.argv[3] if len(sys.argv) > 3 else r"Recall|recall|Updater|Autoupdate|Downloader|nsurlsessiond")
began = told = time.time()
sent, got, peers, rounds, fails = {}, {}, collections.defaultdict(set), 0, 0


def say(text):
    with open(log, "a") as out:
        out.write("SENT " + text + "\n")


def total(last=""):
    if not rounds:
        return say("NOT MEASURED, the counter gave nothing")
    groups = collections.defaultdict(lambda: [0, 0])
    for name in sent:
        group = groups[name.rsplit(".", 1)[0]]
        group[0] += sent[name]
        group[1] += got[name]
    shown = {name: {"out": a, "in": b, "to": sorted(peers[name])[:12]} for name, (a, b) in groups.items()}
    say(f"{last}minute {round((time.time() - began) / 60)} looks {rounds} counter restarts {fails} bytes to and from outside this Mac {shown or 'none seen'}")


def ended():
    try:
        return re.search(r"^(STEP \S+ checking what was kept|LONG FINISHED)", log.read_text(errors="replace"), re.M)
    except OSError:
        return None


asked = 0.0


while time.time() - began < 12 * 3600:
    counter = subprocess.Popen(["/usr/bin/nettop", "-L", "0", "-s", "10", "-x", "-n", "-t", "external", "-J", "bytes_in,bytes_out"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, bufsize=1)
    base, now = (dict(sent), dict(got)), None
    quiet = time.time()
    lines = queue.Queue()
    threading.Thread(target=lambda: [lines.put(line) for line in counter.stdout], daemon=True).start()
    while counter.poll() is None and time.time() - quiet < 120:
        try:
            line = lines.get(timeout=1).strip()
        except queue.Empty:
            line = None
        if line:
            quiet = time.time()
            cells = line.split(",")
            if line.startswith(",bytes_in"):
                rounds += 1
                now = None
            elif "<->" in cells[0]:
                if now:
                    peers[now].add(cells[0].split("<->")[1])
            elif len(cells) > 2 and cells[1].isdigit():
                now = cells[0].rsplit(".", 1)[0] if names.match(cells[0]) else None
                if now:
                    got[cells[0]] = max(got.get(cells[0], 0), base[1].get(cells[0], 0) + int(cells[1]))
                    sent[cells[0]] = max(sent.get(cells[0], 0), base[0].get(cells[0], 0) + int(cells[2]))
        if time.time() - told >= every:
            told = time.time()
            total()
        if time.time() - asked < 15:
            continue
        asked = time.time()
        if ended():
            counter.kill()
            total("AT THE END ")
            raise SystemExit
    counter.kill()
    fails += 1
    time.sleep(5)
total("AT THE END ")
