import collections, ctypes, datetime, http.server, json, os, pathlib, random, re, signal, subprocess, sys, threading, time, urllib.error, urllib.parse, urllib.request

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parents[1] / "scripts"))
from measure_resources import RUSAGE_INFO_V6, RusageInfoV6, libproc

work = pathlib.Path(sys.argv[2])
NOUNS = "lantern harbor copper orchard bicycle blanket window mountain pencil kitchen tiger garden violin hammer curtain island pepper wagon mirror engine ladder pillow river basket candle dragon feather guitar helmet jacket kettle lemon magnet needle onion parrot quilt rocket saddle tunnel umbrella valley whistle yogurt zebra anchor button castle diamond elbow falcon giraffe hotel insect jungle koala lobster monkey".split()
WORDS = "the plan for garden budget needs another look before spring because our supplier moved every delivery and nobody told the team about new prices so we should compare both offers then decide which one fits a smaller office while keeping some money for travel training and repairs".split()
SHAPES = ["We put the {} next to the {} before lunch.", "Somebody left a {} and a {} in the office.", "The {} arrived today, but the {} is still missing.", "Please draw a {} beside the {} on the second page.", "Nobody wanted the {} until we painted the {}.", "The invoice says one {} and one {}."]
SYSTEM = {"replayd", "WindowServer", "coreaudiod", "tccd", "launchservicesd", "VTEncoderXPCService", "ControlCenter", "systemstatusd", "aned", "audiomxd", "runningboardd", "lsd"}
READ = {"TextEdit", "Safari", "com.apple.WebKit.WebContent", "com.apple.WebKit.GPU", "com.apple.WebKit.Networking", "Terminal"}
CYCLE = [("write", 12), ("web", 12), ("terminal", 8), ("switch", 8), ("still", 5), ("call", 10), ("break", 5)]
BREAKS = ["idle", "display", "lock", "sleep"]
MOVING = {"write", "web", "terminal", "switch", "call"}


def say(*parts):
    print(*parts, flush=True)


def voices():
    folder = work / "voices"
    folder.mkdir()
    for number in range(24):
        pick = random.Random(number)
        nouns = pick.sample(NOUNS, 20)
        lines = [pick.choice(SHAPES).format(nouns[i], nouns[i + 1]) for i in range(0, 20, 2)]
        (folder / f"v{number:02d}.txt").write_text(" ".join(lines))


if sys.argv[1] == "voices":
    voices()
    raise SystemExit(0)

app, arm, hours = pathlib.Path(sys.argv[3]), sys.argv[4], float(sys.argv[5])
HANDS, FLAG, CALL = str(work / "hands"), str(work / "print-now"), str(work / "Call.app")
data = work / "data"
PORT = 48731
cycles = 0 if arm in ("calls", "notes", "rounds") else max(4, round(hours))
scale = hours / max(1, cycles) if arm != "rounds" else hours / 5
env = dict(os.environ, RECALL_DATA_DIR=str(data), RECALL_MODELS_DIR=str(work / "models"), RECALL_KEYCHAIN_SERVICE=f"longtest.{os.getpid()}", RECALL_TEST_HOOKS="1")
if arm == "notes":
    env.pop("RECALL_TEST_HOOKS")
marks, spans, calls, tries, problems = {}, [], [], [], collections.Counter()


class Site(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        found = re.search(r"\?(zqp[a-z]{8})$", self.path)
        number = re.match(r"/page(\d+)\.html", self.path)
        if not number:
            return self.send_error(404)
        if found:
            marks.setdefault(found.group(1), (time.time(), "web"))
        body = PAGES[int(number.group(1)) % len(PAGES)].encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass


def make_pages():
    r = random.Random(5)
    text = lambda n: " ".join(r.choice(WORDS) for _ in range(n)).capitalize() + "."
    made = []
    for _ in range(12):
        parts = []
        for part in range(14):
            parts.append(f"<h2>{text(5)}</h2>" + "".join(f"<p>{text(45)}</p>" for _ in range(3)))
            if part % 3 == 0:
                parts.append(f"<svg width=640 height=220><rect width=640 height=220 fill='hsl({r.randrange(360)} 60% 55%)'/><circle cx={r.randrange(600)} cy=110 r=80 fill=white /></svg>")
        made.append("<!doctype html><meta charset=utf-8><title>Page</title><style>body{font:16px/1.5 system-ui;max-width:760px;margin:2em auto}</style><h1 id=m></h1><script>const m=location.search.slice(1)||'start';document.title='Page '+m;document.getElementById('m').textContent='Page '+m</script>" + "".join(parts))
    return made


PAGES = make_pages()


def seconds(text):
    days, _, rest = text.rpartition("-")
    total = 0.0
    for part in rest.split(":"):
        total = total * 60 + float(part)
    return total + (int(days) * 86400 if days else 0)


def group(path):
    if path.removeprefix("/private").startswith(str(app).removeprefix("/private")):
        return "Recall:" + path.rsplit("/", 1)[-1]
    return path.rsplit("/", 1)[-1].strip("()")


def ps():
    found = {}
    for line in subprocess.run(["/bin/ps", "-Axo", "pid=,time=,comm="], capture_output=True, text=True).stdout.splitlines():
        pid, used, path = line.split(None, 2)
        found[int(pid)] = (group(path), seconds(used))
    return found


def usage(pid):
    info = RusageInfoV6()
    return info if libproc.proc_pid_rusage(pid, RUSAGE_INFO_V6, ctypes.byref(info)) == 0 else None


class Tally:
    def __init__(self):
        self.cpu, self.peak, self.memory = collections.Counter(), collections.Counter(), {}
        self.began, self.active, self.off, self.written = time.time(), 0.0, 0.0, 0

    def rates(self):
        length = max(1, time.time() - self.began)
        table = collections.Counter()
        for name, used in self.cpu.items():
            if name.startswith("Recall:"):
                table["recall"] += used
            elif name in SYSTEM:
                table[name] += used
            elif name in READ:
                table["apps read"] += used
        return {name: round(used / length * 100, 2) for name, used in table.items() if used / length >= 0.0005}


class Watch(threading.Thread):
    def __init__(self):
        super().__init__(daemon=True)
        self.lock = threading.Lock()
        self.last, self.use = ps(), {}
        self.ten, self.block = Tally(), Tally()
        self.recall, self.present, self.count, self.ended = None, False, 0, False
        self.states, self.lines, self.heard = collections.Counter(), [], []
        self.sizes, self.told = [], 0.0

    def status(self):
        try:
            return json.loads((data / "app-status.json").read_text())
        except (OSError, ValueError):
            return {}

    def recording(self):
        return self.why_not() is None

    def why_not(self):
        state = self.status()
        away = (state.get("lifecycle") or {}).get("away")
        written = state.get("writtenAt")
        try:
            age = time.time() - (when(written) if isinstance(written, str) else written + 978307200)
        except (TypeError, ValueError):
            age = 0
        if age > 120:
            return "status is old"
        return None if state.get("state") == "recording" and not away else f"{state.get('state')} away {away}"

    def tick(self, span):
        now = ps()
        with self.lock:
            for pid, (name, used) in now.items():
                before = self.last.get(pid)
                spent = max(0, used - before[1]) if before and before[0] == name else (used if pid not in self.last else 0)
                for tally in (self.ten, self.block):
                    tally.cpu[name] += spent
            self.last = now
            held = 0.0
            for pid, (name, _) in now.items():
                if not name.startswith("Recall:"):
                    continue
                info = usage(pid)
                if info is None:
                    continue
                size = info.ri_phys_footprint / 1048576
                held += size
                if self.recall and pid == self.recall.pid:
                    self.sizes.append((time.time(), pid, size))
                before = self.use.get(pid, 0)
                self.use[pid] = info.ri_diskio_byteswritten
                for tally in (self.ten, self.block):
                    tally.memory[name] = size
                    tally.peak[name] = max(tally.peak[name], size, getattr(info, "ri_interval_max_phys_footprint", 0) / 1048576 if tally is self.ten else 0)
                    tally.written += max(0, info.ri_diskio_byteswritten - before)
            for tally in (self.ten, self.block):
                tally.peak["all"] = max(tally.peak["all"], held)
            if self.recall and self.present:
                reason = self.why_not()
                good = reason is None
                for tally in (self.ten, self.block):
                    tally.active += span
                    tally.off += 0 if good else span
                if not good:
                    self.states[reason] += round(span)

    def run(self):
        last = time.time()
        while not self.ended:
            time.sleep(5)
            now = time.time()
            try:
                self.tick(now - last)
                recall = self.recall
                if recall and now - self.told >= 270:
                    self.told = now
                    self.real_memory(recall.pid)
                if recall and now - self.ten.began >= 600:
                    self.row(recall.pid)
            except Exception as error:
                problems[f"the test's own measuring failed: {type(error).__name__}"] += 1
            last = now

    def real_memory(self, pid):
        out = subprocess.run(["/usr/bin/top", "-l", "1", "-pid", str(pid), "-stats", "pid,mem,cmprs,cpu"], capture_output=True, text=True, timeout=60).stdout
        cells = (out.splitlines() or [""])[-1].split()
        shown = cells[1:3] if cells[:1] == [str(pid)] else ["none", "none"]
        say("MEM", time.strftime("%H:%M:%S"), "minute", round((time.time() - started) / 60), "pid", pid, "top", shown[0], "compressed", shown[1], "footprint", round(self.sizes[-1][2], 1) if self.sizes else None)

    def fresh_block(self):
        self.tick(0)
        with self.lock:
            done, self.block = self.block, Tally()
        return done

    def row(self, pid):
        with self.lock:
            done, self.ten = self.ten, Tally()
        self.count += 1
        for each, (name, _) in list(self.last.items()):
            if name.startswith("Recall:") and hasattr(libproc, "proc_reset_footprint_interval"):
                libproc.proc_reset_footprint_interval(each)
        files = [f for f in data.rglob("*") if f.is_file()]
        size = 0
        database = 0
        for file in files:
            try:
                bytes_ = file.stat().st_size
            except OSError:
                continue
            size += bytes_
            database += bytes_ if ".db" in file.name else 0
        opened = subprocess.run(["/usr/sbin/lsof", "-p", str(pid)], capture_output=True, text=True).stdout.count("\n")
        threads = subprocess.run(["/bin/ps", "-M", str(pid)], capture_output=True, text=True).stdout.count("\n") - 1
        say("TEN", json.dumps({
            "n": self.count, "at": int(time.time()), "s": round(time.time() - done.began), "cpu": done.rates(),
            "mem": {k: round(v, 1) for k, v in done.memory.items()}, "peak": {k: round(v, 1) for k, v in done.peak.items()},
            "wrote_mb": round(done.written / 1048576, 1), "data_mb": round(size / 1048576, 1), "db_mb": round(database / 1048576, 1), "files": len(files),
            "open": opened, "threads": threads, "present_s": round(done.active), "off_s": round(done.off),
            "free_gb": round(os.statvfs(work).f_bavail * os.statvfs(work).f_frsize / 1e9, 1),
        }, separators=(",", ":")))
        lines = [line.replace("\n", " ")[:230] for line in self.status().get("sources") or []]
        for line in lines:
            if line.lstrip().split(":")[0] not in {old.lstrip().split(":")[0] for old in self.lines} or self.count % 6 == 1 or re.search("fail|not answering|saving nothing|retry|stuck|error", line):
                say("  LINE", line)
        self.lines = lines
        if self.count % 6 == 0:
            kinds(pid)


def kinds(pid):
    try:
        text = subprocess.run(["/usr/bin/footprint", str(pid)], capture_output=True, text=True, timeout=60).stdout
    except (OSError, subprocess.TimeoutExpired) as error:
        return say("  KINDS failed", str(error)[:100])
    lines = [re.sub(r"\s+", " ", line).strip()[:90] for line in text.splitlines() if re.match(r"\s*[\d.]+ [KMG]?B\s", line)]
    say("  KINDS", time.strftime("%H:%M:%S"), " | ".join(lines[:16])[:1500])


def live_heap(when):
    began = time.strftime("%H:%M:%S")
    try:
        text = subprocess.run(["/usr/bin/vmmap", "-summary", str(watch.recall.pid)], capture_output=True, text=True, timeout=120).stdout
    except (OSError, subprocess.TimeoutExpired) as error:
        return say("  HEAP failed", str(error)[:100])
    say("  HEAP", when, "app stopped by this look from", began, "to", time.strftime("%H:%M:%S"), "|", " | ".join(re.sub(r"\s+", " ", line)[:90] for line in text.splitlines() if re.match(r"(MALLOC|DefaultMalloc|IOSurface|VM_ALLOCATE|TOTAL|Physical)", line))[:1500])


def command(*parts, limit=60):
    try:
        done = subprocess.run([str(app / "Contents/MacOS/recall"), *parts], env=env, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=limit)
        return (done.stdout + done.stderr).strip().replace("\n", " | ")[:400]
    except subprocess.TimeoutExpired:
        problems["command timed out: " + " ".join(parts)] += 1
        return "TIMED OUT " + " ".join(parts)


def step(*parts):
    say("STEP", time.strftime("%H:%M:%S"), *parts)


def question():
    try:
        shown = subprocess.run([HANDS, "windows"], capture_output=True, text=True, timeout=60).stdout
    except (OSError, subprocess.TimeoutExpired):
        problems["could not look for questions from macOS"] += 1
        return False
    asking = re.findall("UserNotificationCenter|UniversalAccessAuthWarn|SecurityAgent|CoreServicesUIAgent", shown)
    if asking:
        problems["macOS asked something: " + asking[0]] += 1
        say("MACOS ASKS SOMETHING, nobody answers it:", ", ".join(sorted(set(asking))))
    return bool(asking)


def press(pid, *titles):
    for title in titles:
        say(" ", subprocess.run([HANDS, "press", str(pid), title], capture_output=True, text=True).stdout.strip())
        time.sleep(3)


def start_recall(first):
    log = open(work / "app.log", "a")
    process = subprocess.Popen([str(app / "Contents/MacOS/RecallApp")], env=env, stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT)
    threading.Thread(target=process.wait, daemon=True).start()
    time.sleep(10)
    if first:
        press(process.pid, "Start recording", "Done")
    began = time.time()
    while time.time() - began < 90 and not watch.recording():
        time.sleep(1)
    say("RECALL pid", process.pid, "recording", watch.recording(), "after", round(time.time() - began, 1), "s, wrote", watch.status().get("state"), str(watch.status().get("message"))[:200])
    return process


def merge(name, changes):
    file = data / name
    try:
        state = json.loads(file.read_text())
    except (OSError, ValueError):
        state = {}
    state.update(changes)
    part = file.with_suffix(".part")
    part.write_text(json.dumps(state))
    part.chmod(0o600)
    part.replace(file)


def open_apps():
    subprocess.run(["/usr/bin/open", "-a", "Terminal", str(script)])
    subprocess.run(["/usr/bin/open", "-a", "Safari", base + "/page0.html"])
    subprocess.run(["/usr/bin/open", "-a", "TextEdit", str(work / "note.txt")])
    time.sleep(10)


def drive(kind, length):
    began = time.time()
    try:
        out = subprocess.run([HANDS, "drive", kind, str(length), base, FLAG, CALL], stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=length + 120).stdout
    except subprocess.TimeoutExpired:
        problems["hands got stuck: " + kind] += 1
        return
    for line in out.splitlines():
        parts = line.split()
        if parts[:1] == ["SHOWN"]:
            marks[parts[2]] = (float(parts[1]), kind)
        elif parts[:1] == ["NOTSHOWN"]:
            problems["typed but not on screen"] += 1
        else:
            say(" ", line)
    if kind == "terminal" and (work / "terminal.marks").exists():
        for line in (work / "terminal.marks").read_text().splitlines():
            at, mark = line.split()
            marks[mark] = (float(at), "terminal")
    spans.append((began, time.time(), kind))


def ended_by_itself():
    global restarts
    problems["Recall ended by itself"] += 1
    say("RECALL ENDED", watch.recall.returncode, "at", time.strftime("%H:%M:%S"), "minute", round((time.time() - started) / 60, 1))
    restarts += 1
    if restarts > 5:
        raise SystemExit("RECALL KEEPS ENDING")
    watch.recall = start_recall(False)


def revive(back):
    old = watch.recall
    if old is None:
        return
    say("  STUCK", back, "at", time.strftime("%H:%M:%S"), "process", old.poll())
    if old.poll() is None:
        try:
            out = subprocess.run(["/usr/bin/sample", str(old.pid), "2", "-mayDie"], capture_output=True, text=True, timeout=60).stdout
            say("  SAMPLE", " | ".join(re.sub(r"\s+", " ", line).strip()[:110] for line in out[out.find("Call graph"):].splitlines()[:40])[:1800])
        except (OSError, subprocess.TimeoutExpired):
            say("  SAMPLE failed")
        old.kill()
        time.sleep(2)
    say("  RESTARTED BY THE TEST at", time.strftime("%H:%M:%S"), "so the later hours still count")
    watch.recall = None
    watch.recall = start_recall(False)


def hourly_lows(sizes, since, until):
    runs, rising = [], False
    for at, pid, size in sizes:
        if not since <= at <= until:
            continue
        if not runs or runs[-1][0] != pid:
            runs.append((pid, at, {}))
        hour = int((at - runs[-1][1]) // 3600)
        lows = runs[-1][2]
        lows[hour] = min(lows.get(hour, size), size)
    for pid, began, hours_ in runs:
        ended = max(at for at, who, _ in sizes if who == pid and at <= until)
        whole = [hours_[hour] for hour in sorted(hours_) if began + (hour + 1) * 3600 <= ended + 60]
        most = now = 0
        for before, after in zip(whole, whole[1:]):
            now = now + 1 if after > before * 1.02 else 0
            most = max(most, now)
        higher = len(whole) >= 5 and whole[-1] > whole[2] * 1.05
        if len(whole) < 5:
            verdict = "NOT TESTED, under five full hours"
        elif higher:
            verdict = "HIGHER AT THE END than in the third hour" + (", and RISING three hours in a row" if most >= 3 else "")
            problems["memory: higher in the last full hour than in the third"] += 1
        else:
            verdict = "not higher at the end" + (", but rose three hours in a row before, look at the numbers" if most >= 3 else ", never rose three hours in a row")
        rising = rising or most >= 3
        say("MEMORY lowest of each full hour, MB", [round(low, 1) for low in whole], "pid", pid, "rises in a row", most, "| VERDICT", verdict)
    if not runs:
        say("MEMORY NOT TESTED, nothing was measured")
    if rising:
        problems["memory: hourly lows rose three hours in a row"] += 1


def safely(name, task, *parts):
    try:
        return task(*parts)
    except Exception as error:
        problems[f"NOT TESTED, {name}: {type(error).__name__}"] += 1
        say("NOT TESTED,", name, "|", type(error).__name__, str(error)[:150])


def rest(kind, length):
    watch.present = False
    if kind == "idle":
        time.sleep(length)
    else:
        go, back = {"display": ("display-sleep", "display-wake"), "lock": ("lock", "unlock"), "sleep": ("sleep", "wake")}[kind]
        began = time.time()
        gone = command("debug", "simulate", go)
        say("  AWAY", kind, gone)
        time.sleep(max(0, min(90, length - 30) - (time.time() - began)))
        state = watch.status()
        away = (state.get("lifecycle") or {}).get("away")
        left = gone.startswith("handled") and (state.get("state") != "recording" or bool(away))
        say("  STATE", state.get("state"), "away", away)
        slow = not left and "did not answer" in gone or gone.startswith("TIMED OUT")
        if slow and (state.get("state") != "recording" or bool(away)):
            left = True
            problems[f"slow to answer {go}, check"] += 1
        elif not left:
            problems[f"NOT TESTED, {go} did not take effect"] += 1
        back_at = time.time()
        told = command("debug", "simulate", back)
        say("  BACK", kind, told)
        unheard = "is not running" in told or "refused" in told.lower()
        watch.present = left and not unheard
        while time.time() - back_at < 90 and not watch.recording():
            time.sleep(0.5)
        good = watch.recording()
        say("  RECORDING AGAIN" if left else "  NOT TESTED, recording", good, "after", round(time.time() - back_at, 1), "s")
        watch.present = False
        if watch.recall and watch.recall.poll() is not None:
            ended_by_itself()
        elif not good:
            if unheard:
                problems[f"NOT TESTED, {back} never reached Recall"] += 1
            else:
                problems[f"not recording 90 s after {back}, app or test, check"] += 1
            revive(back)
        time.sleep(max(0, length - (time.time() - began)))
    watch.present = True


def sound_part(browser, case, now, length=45):
    began = time.time()
    time.sleep(length - 8)
    for line in watch.status().get("sources") or []:
        if re.search("system|safari|meeting", line.lower()):
            watch.heard.append(line)
            say("  TRY SAYS", browser, "|", case, "|", now, "|", line.replace("\n", " ")[:400])
    try:
        shown = subprocess.run([HANDS, "menu", str(watch.recall.pid)], capture_output=True, text=True, timeout=30).stdout.strip()
    except subprocess.TimeoutExpired:
        shown = "MENU timed out"
    say("  TRY MENU", browser, "|", case, "|", now, "|", shown[:700])
    time.sleep(max(0, length - (time.time() - began)))
    tries.append((browser, case, now, began, time.time()))


def sound_tries():
    def close(name):
        subprocess.run(["/usr/bin/pkill", "-x", name])
        time.sleep(3)

    def show(name):
        extra = ["--args", "--no-first-run", "--no-default-browser-check", "--use-mock-keychain", f"--user-data-dir={work / 'chrome'}"] if name != "Safari" else []
        subprocess.run(["/usr/bin/open", "-a", name, base + "/page0.html", *extra])
        time.sleep(5)

    say("SOUND TRIES call mode", command("call-mode", "on") if arm != "steady" else "on already")
    close("Safari")
    for name in ("Safari", "Google Chrome"):
        if not pathlib.Path(f"/Applications/{name}.app").exists():
            say("SOUND TRIES", name, "is not on this Mac")
            continue
        cases = ["opened during", "opened before"] + (["address typed before"] if name == "Safari" else [])
        for case in cases:
            if case != "opened during":
                show(name)
            if case == "address typed before":
                drive("web", 12)
            subprocess.run(["/usr/bin/open", CALL])
            time.sleep(3)
            if case == "opened during":
                sound_part(name, case, "not open yet")
                show(name)
            sound_part(name, case, "open")
            close(name)
            sound_part(name, case, "closed again")
            close("Call")


def note_tries():
    bundle = work / "Notes.app"
    subprocess.run(["/bin/cp", "-R", CALL, str(bundle)], check=True)
    for change in (["-replace", "CFBundleIdentifier", "-string", "com.microsoft.teams2"]):
        subprocess.run(["/usr/bin/plutil", *change, str(bundle / "Contents/Info.plist")], check=True)
    log = open(work / "join.log", "a")

    def safari(page=0):
        subprocess.run(["/usr/bin/open", "-a", "Safari", f"{base}/page{page}.html"])
        time.sleep(5)

    def close():
        subprocess.run(["/usr/bin/pkill", "-x", "Safari"])
        time.sleep(3)

    def windows(when):
        out = subprocess.run([HANDS, "windows-of", "Safari"], capture_output=True, text=True).stdout
        say("  SAFARI WINDOWS", when, "|", " | ".join(out.splitlines())[:900])

    def part(case, now):
        sound_part("Notes", case, now)
        windows(f"{case}, {now}")

    def call(case, steps):
        process = subprocess.Popen([str(bundle / "Contents/MacOS/Call"), "join"], env=env, stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT)
        time.sleep(10)
        if question():
            raise SystemExit("MACOS ASKS SOMETHING, stopping here")
        if case == "Safari closed":
            say("  ON SCREEN", " | ".join(subprocess.run([HANDS, "windows"], capture_output=True, text=True).stdout.splitlines())[:900])
        for now, step in steps:
            if step:
                step()
            part(case, now)
        if question():
            raise SystemExit("MACOS ASKS SOMETHING, stopping here")
        lines = (work / "join.log").read_text().splitlines()
        say("  CALL APP", " | ".join(lines[:1] + lines[-1:])[:300])
        process.terminate()
        process.wait(20)
        time.sleep(12)

    close()
    call("Safari closed", [("whole call", None)])
    if all("system off" in line for line in watch.heard if line.startswith("Audio")):
        say("NOTES NOT RECOGNISED, stopping here")
        return
    safari()
    drive("web", 12)
    call("address typed before", [("open", None), ("closed again", close)])
    call("during", [("not open yet", None), ("opened by a link", safari), ("address typed", lambda: drive("web", 12)), ("closed again", close)])
    safari()
    safari(1)
    call("second link before", [("open", None)])
    close()
    call("Safari closed at the end", [("whole call", None)])


def fill_history(count):
    told = work / "seed.out"
    with open(told, "w") as out:
        made = subprocess.Popen([str(work / "seed"), str(data), count], env=env, stdin=subprocess.DEVNULL, stdout=out, stderr=subprocess.STDOUT)
        began = time.time()
        while made.poll() is None and time.time() - began < 1500:
            if time.time() - began > 180 and not told.read_text():
                break
            time.sleep(1)
            if int(time.time() - began) % 10 == 5 and question():
                break
    if made.poll() is None:
        say("  ON SCREEN", " | ".join(subprocess.run([HANDS, "windows"], capture_output=True, text=True).stdout.splitlines())[:900])
        made.kill()
        made.wait()
    say("SEED", made.returncode, "wanted", count, "|", told.read_text().strip()[-300:])
    if made.returncode:
        raise SystemExit("NO HISTORY")


def seed(*parts):
    try:
        done = subprocess.run([str(work / "seed"), str(data), *parts], env=env, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=120)
        return (done.stdout + done.stderr).strip()[-300:]
    except subprocess.TimeoutExpired:
        return "TIMED OUT"


def tried_clips():
    text = " ".join(watch.status().get("sources") or [])
    return [max([int(n) for n in re.findall(pattern, text)], default=0) for pattern in (r"(\d+) empty with sound", r"(\d+) chunks transcribed")]


def waiting_clips():
    told = re.search(r"WAITING (\d+)", seed("0", "waiting"))
    return int(told.group(1)) if told else None


def doubts():
    serious = ("NOT TESTED", "stuck", "macOS", "ended by itself", "could not look", "timed out")
    return [name for name, count in problems.items() if any(word in name for word in serious) or "measuring failed" in name and count > 5]


def kept_round(number, since, new):
    time.sleep(45)
    kinds_ = collections.defaultdict(list)
    for mark in new:
        kinds_[marks[mark][1]].append(mark)
    least = {"write": 10, "web": 4, "switch": 4, "terminal": 3}
    shown = {kind: len(kinds_[kind]) for kind in least}
    picked = [mark for kind in least for mark in kinds_[kind][-3:]]
    kept = 0
    for mark in picked:
        answer = ask("/v1/search", q=mark, mode="keyword", limit=5).decode(errors="replace").replace("*", "").lower()
        kept += any(mark in json.dumps(one) for one in json.loads(answer).get("results", []))
    pictures, at = 0, since
    while at < time.time():
        pictures += len(json.loads(ask("/v1/frames", since=stamp(at), until=stamp(min(time.time(), at + 300)), limit=1000)).get("frames", []))
        at += 300
    say("  KEPT round", number, "shown", shown, "searched", len(picked), "found", kept, "pictures", pictures)
    if any(shown[kind] < count * min(1, scale) for kind, count in least.items()):
        problems[f"NOT TESTED, round {number}: too little on screen {shown}"] += 1
    if kept < 0.7 * len(picked) or pictures < 20 * min(1, scale):
        problems[f"NOT TESTED, round {number}: Recall kept too little, {kept} of {len(picked)} marks, {pictures} pictures"] += 1
    return True


def lowest(since, until):
    inside = [(size, pid) for at, pid, size in list(watch.sizes) if since <= at <= until]
    if len(inside) < (until - since) / 15 or len({pid for _, pid in inside}) != 1:
        return None
    return round(min(inside)[0], 1)


def look_inside(when_):
    say("LOOK", when_, "now", round(watch.sizes[-1][2], 1))
    kinds(watch.recall.pid)


def classes(when_):
    try:
        text = subprocess.run(["/usr/bin/heap", "-s", str(watch.recall.pid)], capture_output=True, text=True, timeout=180).stdout
    except (OSError, subprocess.TimeoutExpired) as error:
        return say("  CLASSES failed", str(error)[:100])
    lines = [re.sub(r"\s+", " ", line).strip()[:100] for line in text.splitlines() if re.match(r"\s*\d+\s+\d+\s+[\d.]+\s", line)]
    say("  CLASSES", when_, "count bytes average class |", " | ".join(lines[:14])[:1700] or "nothing listed")


def quiet(name, minutes):
    began = time.time()
    watch.fresh_block()
    drive("still", 20)
    if watch.recall.poll() is None:
        time.sleep(max(0, minutes * 60 * scale - (time.time() - began)))
    ended_ = time.time()
    if watch.recall.poll() is not None:
        problems["NOT TESTED, Recall ended during " + name] += 1
        raise SystemExit("RECALL ENDED, code " + str(watch.recall.poll()) + ", the rounds stop here")
    off = watch.fresh_block().off
    if off > 30 or not watch.recording():
        problems[f"NOT TESTED, {name}: not recording for {round(off)} s of the quiet stretch"] += 1
    parts = [lowest(began + (ended_ - began) * i / 4, began + (ended_ - began) * (i + 1) / 4) for i in range(4)]
    say("QUIET", name, "minutes", round((ended_ - began) / 60), "lowest MB of each quarter", parts, "pid", watch.recall.pid)
    look_inside("end of " + name)
    live_heap("end of " + name)
    classes("end of " + name)
    return parts[-1]


def retry_clips(number):
    before, left = tried_clips(), waiting_clips()
    added = seed("11", "clips")
    say("CLIPS round", number, added)
    if "CLIPS added 11" not in added:
        raise SystemExit("NOT TESTED, the made-up clips could not be added")
    began = time.time()
    watch.present = False
    say("  PAUSE", command("pause"))
    waiting = None
    while time.time() - began < 240:
        time.sleep(15)
        waiting = waiting_clips()
        if None not in (waiting, left) and waiting <= left:
            break
    say("  RESUME", command("resume"))
    while time.time() - began < 330 and not watch.recording():
        time.sleep(1)
    watch.present = True
    time.sleep(20)
    empty, words = (now - old for now, old in zip(tried_clips(), before))
    say("  RETRIED round", number, "waiting before", left, "after", waiting, "clips without text", empty, "with text", words, "seconds", round(time.time() - began), "recording", watch.recording())
    if None in (waiting, left) or waiting > left or empty + words < 11:
        problems[f"NOT TESTED, round {number}: the added clips were not all tried"] += 1
    elif empty < 6:
        problems[f"note, round {number}: Recall heard words in {words} of the noise clips"] += 1


def busy(number):
    retry_clips(number)
    if not watch.recording():
        problems[f"NOT TESTED, round {number}: not recording after the clips"] += 1
    watch.fresh_block()
    before, first = set(marks), time.time()
    say("  CALL MODE", command("call-mode", "on"))
    look_inside(f"round {number}, after the clips")
    subprocess.run(["/usr/bin/pkill", "-x", "Safari"])
    time.sleep(2)
    began = time.time()
    drive("call", 360 * min(1, scale))
    try:
        mode = json.loads((data / "control.json").read_text()).get("callMode") is True
    except (OSError, ValueError):
        mode = False
    calls.append({"from": began, "to": time.time(), "safari": False, "mode": mode, "measured": True})
    look_inside(f"round {number}, after speech")
    time.sleep(45)
    entries = safely("speech", speech_between, began, time.time())
    third = (calls[-1]["to"] - began) / 3
    thirds = [sum(len(text.split()) for at, text in entries or [] if began + i * third - 5 <= at < began + (i + 1) * third - (0 if i == 2 else 5)) for i in range(3)]
    words = sum(thirds)
    say("  HEARD round", number, "words in each third", thirds, "call mode", mode)
    if words < 400 * min(1, scale) or min(thirds) < 60 * min(1, scale) or not mode:
        problems[f"NOT TESTED, round {number}: only {words} words heard in the call, call mode {mode}"] += 1
    subprocess.run(["/usr/bin/open", "-a", "Safari", base + "/page0.html"])
    time.sleep(5)
    for kind, length in (("web", 300), ("write", 240), ("switch", 240), ("terminal", 120)):
        drive(kind, length * min(1, scale))
    look_inside(f"round {number}, after screen changes")
    off = watch.fresh_block().off
    say("  SHOWN round", number, "seconds not recording", round(off))
    if off > 30:
        problems[f"NOT TESTED, round {number}: not recording for {round(off)} s"] += 1
    safely(f"round {number}, what Recall kept", kept_round, number, first, [mark for mark in list(marks) if mark not in before])


def rounds():
    began = time.time()
    drive("write", 120)
    drive("web", 120)
    calm = 0
    while calm < 5 and time.time() - began < 5400 * min(1, scale):
        watch.fresh_block()
        time.sleep(60)
        used = watch.fresh_block().rates().get("recall", 0)
        index = [line for line in watch.status().get("sources") or [] if line.startswith("Meaning index")]
        left = re.search(r"([1-9]\d*) indexed, (\d+) waiting", index[0]) if index else None
        calm = calm + 1 if used < 15 and left and int(left.group(2)) < 50 else 0
    say("WARM-UP minutes", round((time.time() - began) / 60), "calm" if calm >= 5 else "STILL BUSY", index[:1])
    if calm < 5:
        problems["NOT TESTED, the made-up history was still being indexed, so the lows are not a fair start"] += 1
        raise SystemExit("NOT MEASURED, the made-up history never finished indexing")
    lows = [quiet("start", 15)]
    for number in (1, 2, 3):
        busy(number)
        if question():
            raise SystemExit("MACOS ASKS SOMETHING, stopping here")
        lows.append(quiet(f"round {number}", 60))
        steps = [round(b - a, 1) if a is not None and b is not None else None for a, b in zip(lows, lows[1:])]
        say("ROUNDS lows MB", lows, "steps", steps)
    question()
    say("DOUBTS", doubts())
    if None in lows:
        problems["NOT TESTED, a quiet stretch has no low"] += 1
        say("ROUNDS VERDICT NOT MEASURED, see DOUBTS")
    else:
        least = max(5, lows[1] * 0.03)
        up = [b - a > least for a, b in zip(lows[1:], lows[2:])]
        if all(up):
            verdict = "GROWS EVERY ROUND" + (", but see DOUBTS" if doubts() else "")
        elif doubts():
            verdict = "NOT MEASURED, see DOUBTS"
        elif any(up):
            verdict = "GREW IN ONE OF TWO REPEATS, look at the numbers"
        else:
            verdict = f"no growth above {round(least, 1)} MB per round after the first"
        say("ROUNDS VERDICT", verdict, "| rule: growth is when the lows after rounds 2 and 3 are each more than", round(least, 1), "MB above the one before")


def score_tries():
    for browser, case, now, began, ended in tries:
        entries = speech_between(began - 30, ended + 30)
        if entries is None:
            continue
        inside = [(at, text) for at, text in entries if began <= at <= ended]
        said = sum(len(text.split()) for _, text in inside)
        say("SOUND TRY", browser, "|", case, "|", now, "| words", said, "in", round(ended - began), "s, first after", round(inside[0][0] - began, 1) if inside else None, "last after", round(inside[-1][0] - began, 1) if inside else None)


def sound_line(with_safari):
    for line in watch.status().get("sources") or []:
        if "system" in line.lower():
            say("CALL SOUND Safari open", with_safari, "|", line.replace("\n", " ")[:400])


def block(kind, length, cycle):
    before = watch.fresh_block()
    if kind == "break":
        rest(BREAKS[cycle % 4], length)
    elif kind == "call":
        with_safari = cycle % 2 == 0
        if not with_safari:
            subprocess.run(["/usr/bin/pkill", "-x", "Safari"])
            time.sleep(2)
        mode = False
        if watch.recall:
            told = command("call-mode", "on")
            mode = "call mode on" in told
            say("  CALL MODE", told)
        began = time.time()
        for part in (0.4, 0.8) if watch.recall else ():
            threading.Timer(length * part, sound_line, (with_safari,)).start()
        drive("call", length)
        if watch.recall:
            try:
                mode = mode and json.loads((data / "control.json").read_text()).get("callMode") is True
            except (OSError, ValueError):
                mode = False
        calls.append({"from": began, "to": time.time(), "safari": with_safari, "mode": mode, "measured": bool(watch.recall)})
        if arm != "steady" and watch.recall:
            say("  CALL MODE", command("call-mode", "off"))
        if not with_safari:
            subprocess.run(["/usr/bin/open", "-a", "Safari", base + "/page0.html"])
            time.sleep(5)
    else:
        drive(kind, length)
    done = watch.fresh_block()
    name = BREAKS[cycle % 4] if kind == "break" else kind
    say("BLOCK" if watch.recall else "BASE", json.dumps({"at": time.strftime("%H:%M:%S"), "kind": kind, "name": name, "cycle": cycle, "s": round(time.time() - done.began), "cpu": done.rates(), "off_s": round(done.off)}, separators=(",", ":")))
    (rows if watch.recall else bases).append((kind, time.time() - done.began, done.rates()))


def ask(path, **parameters):
    request = urllib.request.Request(f"http://127.0.0.1:{PORT}{path}?" + urllib.parse.urlencode(parameters))
    request.add_header("Authorization", "Bearer " + (data / "server-token").read_text().strip())
    for attempt in range(3):
        try:
            with urllib.request.urlopen(request, timeout=60) as reply:
                return reply.read()
        except (OSError, urllib.error.URLError) as error:
            code = getattr(error, "code", type(error).__name__)
            if path != "/v1/health":
                problems[f"request failed once, {path}: {code}"] += 1
            if attempt == 2 or getattr(error, "code", 503) not in (429, 500, 503):
                raise
            time.sleep(3)


def stamp(moment):
    return datetime.datetime.fromtimestamp(moment, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def when(text):
    return datetime.datetime.fromisoformat(text.replace("Z", "+00:00")).timestamp()


def texts(value):
    if isinstance(value, dict):
        if isinstance(value.get("text"), str) and value.get("startedAt"):
            yield when(value["startedAt"]), value["text"]
        else:
            for part in value.values():
                yield from texts(part)
    elif isinstance(value, list):
        for part in value:
            yield from texts(part)


def speech_between(since, until):
    entries, at = [], since
    for _ in range(400):
        page = json.loads(ask("/v1/transcript", since=stamp(at), until=stamp(until), limit=2000))
        entries += texts(page)
        if not page.get("hasMore") or when(page["nextSince"]) <= at:
            break
        at = when(page["nextSince"])
    if page.get("hasMore"):
        problems["speech list not read to its end"] += 1
        say("  NOT TESTED: the speech list was not read to its end")
        return None
    return sorted(set(entries))


def find_marks(since, until, keep):
    kinds, lost, broken, row = collections.defaultdict(lambda: [0, 0]), [], 0, 0
    left = 0
    for mark, (at, kind) in sorted(marks.items(), key=lambda item: item[1][0]):
        if not since <= at <= until:
            continue
        if row >= 5:
            left += 1
            continue
        kinds[kind][0] += 1
        try:
            answer = ask("/v1/search", q=mark, mode="keyword", limit=5).decode(errors="replace").replace("*", "").lower()
            seen = [r for r in json.loads(answer).get("results", []) if mark in json.dumps(r)]
        except (OSError, ValueError, urllib.error.URLError) as error:
            broken += 1
            row += 1
            kinds[kind][0] -= 1
            problems[f"search failed: {str(error)[:60]}"] += 1
            continue
        row = 0
        if seen:
            kinds[kind][1] += 1
            if keep:
                found.append(at)
        else:
            lost.append((at, kind, mark))
    for kind, (shown, kept) in kinds.items():
        say("SHOWN", kind, "shown", shown, "found", kept, "percent", round(100 * kept / max(1, shown), 1))
    say("LOST", len(lost), "searches that failed", broken)
    if broken or left:
        problems["NOT TESTED, marks nobody could search for"] += broken + left
        say("NOT TESTED,", broken + left, "marks, because searching failed")
    for at, kind, mark in lost[:60]:
        say("  MISSING", kind, mark, "at minute", round((at - started) / 60, 1))


def open_pictures(since, until, limit):
    frames, at = {}, since - 5
    while at < until:
        page = json.loads(ask("/v1/frames", since=stamp(at), until=stamp(min(until, at + 300)), limit=1000))
        for frame in page.get("frames", []):
            frames[frame["id"]] = when(frame["capturedAt"])
        if page.get("hasMore"):
            problems["more than 1000 pictures in 5 minutes"] += 1
        at += 300
    order = sorted(frames)
    random.Random(3).shuffle(order)
    good, bad, began = 0, collections.Counter(), time.time()
    for number in order:
        if time.time() - began > limit:
            break
        try:
            image = ask("/v1/frame", id=number)
            if image[:2] == b"\xff\xd8" and len(image) > 2000:
                good += 1
            else:
                bad["odd picture"] += 1
        except (OSError, urllib.error.URLError) as error:
            bad[str(error)[:80]] += 1
    say("PICTURES listed", len(frames), "opened", good, "failed", dict(bad), "seconds", round(time.time() - began))
    return sorted(frames.values())


def gaps(times):
    total, worst, by_kind = 0.0, [], collections.Counter()
    for began, ended, kind in spans:
        if kind not in MOVING or began < started:
            continue
        inside = [began] + [t for t in times if began <= t <= ended] + [ended]
        for before, after in zip(inside, inside[1:]):
            extra = after - before - 60
            if extra > 0:
                total += extra
                by_kind[kind] += extra
                worst.append((round(after - before), kind, round((before - started) / 60, 1)))
    moving = sum(e - b for b, e, k in spans if k in MOVING and b >= started)
    if arm in ("steady", "rounds"):
        say("NOTHING KEPT in calls is not a loss here: with something hidden, the list leaves out pictures of apps it can't be sure of. See ROWS in call.")
    say("NOTHING KEPT seconds", round(total), "of", round(moving), "by kind", {k: round(v) for k, v in by_kind.items()}, "longest", sorted(worst, reverse=True)[:8])


def hear(since):
    played = []
    try:
        for line in (work / "meeting.log").read_text().splitlines():
            at, name, ok, length = line.split()
            played.append((float(at), name, ok == "true", float(length)))
    except OSError:
        return say("SPEECH nothing was played")
    for number, one in enumerate(call for call in calls if call["measured"] and call["from"] >= since):
        if not one["mode"]:
            say("SPEECH call", number, "NOT TESTED, Call Mode was off before or during it")
            continue
        entries = speech_between(one["from"] - 30, one["to"] + 60)
        if entries is None:
            continue
        scores = []
        for at, name, ok, length in played:
            if not ok or not one["from"] <= at or at + length > one["to"]:
                continue
            said = set(re.findall("[a-z]+", (work / "voices" / f"{name}.txt").read_text().lower())) & set(NOUNS)
            heard = " ".join(text for start, text in entries if at - 25 <= start <= at + length + 10).lower()
            scores.append(sum(word in heard for word in said) / max(1, len(said)))
        say("SPEECH call", number, "Safari open after a typed address" if one["safari"] else "Safari closed", "pieces said", len(scores), "well heard", sum(s >= 0.7 for s in scores), "not heard", sum(s < 0.2 for s in scores), "average", round(sum(scores) / max(1, len(scores)), 2), "clips with words", len(entries))


def interim(since, until):
    say("INTERIM minutes", round((since - started) / 60), "to", round((until - started) / 60))
    began = time.time()
    try:
        find_marks(since, until, False)
        open_pictures(since, until, 60)
        hear(since)
    except (OSError, ValueError, KeyError) as error:
        problems[f"interim check: {str(error)[:80]}"] += 1
    say("INTERIM took", round(time.time() - began), "s")


def compare():
    base_by = {kind: rates for kind, _, rates in bases}
    total, parts, lasted = 0.0, collections.Counter(), 0.0
    for kind, length, rates in rows:
        before = base_by.get(kind)
        if before is None:
            continue
        lasted += length
        for name in set(rates) | set(before):
            parts[name] += (rates.get(name, 0) - before.get(name, 0)) * length
    say("ADDED CPU, percent of one core", {name: round(value / max(1, lasted), 2) for name, value in parts.most_common()}, "total", round(sum(parts.values()) / max(1, lasted), 2), "without WindowServer", round(sum(v for k, v in parts.items() if k != "WindowServer") / max(1, lasted), 2))


bases, rows, found = [], [], []
data.mkdir(mode=0o700)
(work / "note.txt").write_text("Planning notes\n\n")
script = work / "build.command"
script.write_text(f"""#!/bin/bash
n=0
while true; do
  if [ -e '{FLAG}' ]; then
    n=$((n + 1))
    echo "[$n] Compiling Module$((n * 7 % 90)) Source$((RANDOM % 400)).swift took $((RANDOM % 900)) ms"
    if [ $((n % 40)) = 0 ]; then
      at=$(date +%s)
      mark=zqb$(echo $at | tr 0-9 a-j)
      echo "warning: value $mark was never used"
      echo "$at $mark" >> '{work}/terminal.marks'
    fi
    sleep 0.4
  else
    sleep 2
  fi
done
""")
script.chmod(0o755)
server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Site)
threading.Thread(target=server.serve_forever, daemon=True).start()
base = f"http://127.0.0.1:{server.server_address[1]}"
crashes = pathlib.Path.home() / "Library/Logs/DiagnosticReports"
old_crashes = set(crashes.glob("*Recall*")) | set(crashes.glob("*recall*"))
watch = Watch()
started = time.time() + 10 ** 9
restarts = 0
try:
    say("PLAN", arm, "hours", hours, "cycles", cycles, "scale", round(scale, 3), subprocess.run([HANDS, "access"], capture_output=True, text=True).stdout.strip())
    step("measuring without Recall")
    open_apps()
    watch.start()
    for kind, minutes in CYCLE:
        if kind != "break" and cycles:
            block(kind, max(25, min(240, minutes * 60 * scale)), 0)
    step("first transcription")
    began = time.time()
    voice = work / "voice.wav"
    subprocess.run(["/usr/bin/afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(work / "Call.app/Contents/Resources/v00.aiff"), str(voice)])
    say("TRANSCRIBE", command("transcribe", str(voice), limit=900)[-300:], "seconds", round(time.time() - began))
    if arm in ("steady", "rounds"):
        merge("config.json", {**({"transcriptionTier": "heavy"} if arm == "rounds" else {}), "server": {"enabled": True, "port": PORT}, "claudeHiddenBundleIDs": ["com.apple.Notes"], "claudeHiddenHosts": ["mail.example.test"]})
        step("filling history")
        fill_history("76000" if hours >= 1 and arm != "rounds" else "5000")
    if arm in ("served", "calls", "notes"):
        merge("config.json", {"server": {"enabled": True, "port": PORT}})
    if arm == "notes":
        made = subprocess.run(["/usr/bin/defaults", "write", "test.example.recall-long", "meetingNotesPreference.teams", "always"], capture_output=True, text=True)
        say("NOTES always for calls", made.returncode, made.stderr.strip()[:200])
        build = subprocess.run(["/usr/sbin/sysctl", "-n", "kern.osversion"], capture_output=True, text=True).stdout.strip()
        (data / "lock-check.json").write_text(json.dumps({"build": build, "learnedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}))
    step("opening Recall")
    recall = start_recall(True)
    if question():
        raise SystemExit("MACOS ASKS SOMETHING, stopping here")
    if arm in ("steady", "rounds"):
        merge("control.json", {"visualTrial": {"steadySampling": True, "keepUnreadAddressLocally": False}, "callMode": True})
        time.sleep(8)
    if not watch.recording():
        for line in watch.status().get("sources") or []:
            say("  ", line[:260])
        raise SystemExit("NOT RECORDING")
    step("normal use")
    started = looked = time.time()
    watch.fresh_block()
    with watch.lock:
        watch.ten = Tally()
    watch.recall, watch.present = recall, True
    for cycle in range(cycles):
        for kind, minutes in CYCLE:
            if watch.recall.poll() is not None:
                ended_by_itself()
            block(kind, minutes * 60 * scale, cycle)
            if kind == "still" and cycle in (0, cycles - 1):
                live_heap("quiet, first hour" if cycle == 0 else "quiet, last hour")
            asked = question()
            if asked:
                break
        if asked:
            break
        if arm != "default" and cycle % 2 == 1 and cycle + 1 < cycles:
            safely("interim check", interim, looked, time.time() - 90)
            looked = time.time() - 90
            watch.fresh_block()
    if arm == "calls":
        sound_tries()
    if arm == "notes":
        note_tries()
    if arm == "rounds":
        rounds()
    ended = time.time()
    watch.present = False
    time.sleep(90)
    safely("last row", watch.row, watch.recall.pid)
    say("NOT RECORDING while present", dict(watch.states))
    began = time.time()
    step("quitting")
    say("QUIT", command("quit"))
    try:
        watch.recall.wait(60)
    except subprocess.TimeoutExpired:
        problems["did not quit in 60 s"] += 1
        watch.recall.kill()
    say("QUIT took", round(time.time() - began, 1), "s, exit", watch.recall.poll())
    watch.recall = None
    merge("config.json", {"server": {"enabled": True, "port": PORT}})
    again = start_recall(False)
    for _ in range(60):
        try:
            ask("/v1/health")
            break
        except (OSError, urllib.error.URLError):
            time.sleep(1)
    step("checking what was kept")
    safely("memory", hourly_lows, list(watch.sizes), started, ended) if arm != "rounds" else None
    safely("added CPU", compare)
    safely("marks", find_marks, started, ended, True)
    times = safely("pictures", open_pictures, started, ended, 900)
    if times is not None:
        safely("gaps", gaps, sorted(times + found))
    safely("speech", hear, started)
    safely("call cases", score_tries)
    if arm in ("steady", "rounds"):
        say("ROWS", command("debug", "rows", "--from", stamp(started), "--to", stamp(ended)))
        for number, (began, done, kind) in enumerate(span for span in spans if span[0] >= started and span[2] == "call"):
            say("ROWS in call", number, round(done - began), "s", command("debug", "rows", "--from", stamp(began), "--to", stamp(done)))
    for line in watch.status().get("sources") or []:
        say("  LAST", line.replace("\n", " ")[:260])
    command("quit")
    time.sleep(5)
    if again.poll() is None:
        again.kill()
finally:
    watch.ended = True
    new = (set(crashes.glob("*Recall*")) | set(crashes.glob("*recall*"))) - old_crashes
    say("CRASH REPORTS", len(new), sorted(f.name for f in new)[:10])
    text = (work / "app.log").read_text(errors="replace").strip() if (work / "app.log").exists() else ""
    if text:
        say("APPLOG", text[-600:].replace("\n", " | "))
    say("PROBLEMS", dict(problems))
    server.shutdown()
say("LONG DONE")
