import collections, ctypes, json, os, pathlib, random, signal, subprocess, sys, threading, time

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parents[1] / "scripts"))
from measure_resources import RUSAGE_INFO_V6, RusageInfoV6, TICKS_TO_SECONDS, libproc

work, app, commit, plan = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), sys.argv[3], sys.argv[4]
APPS = {"after": app, "before": work / "before/Recall.app"}
HOUR = str(work / "hour")
BLOCKS = [("write", 12), ("web", 12), ("terminal", 8), ("switch", 8), ("still", 5), ("nobody", 5), ("call", 10)]
SYSTEM = {"replayd", "WindowServer", "coreaudiod", "tccd", "launchservicesd", "VTEncoderXPCService", "ControlCenter", "systemstatusd", "aned", "audioaccessoryd", "audiomxd", "runningboardd", "lsd"}
READ = {"TextEdit", "Safari", "com.apple.WebKit.WebContent", "com.apple.WebKit.GPU", "com.apple.WebKit.Networking", "Terminal", "Meeting"}
if plan == "speech":
    BLOCKS = [("write", 12), ("call", 10), ("nobody", 5)]
if plan == "launch-sound":
    BLOCKS = [("write", 15), ("still", 10), ("nobody", 5), ("call", 30)]
FLAG = str(work / "print-now")
MEETING = str(work / "Meeting.app")


def say(*parts):
    print(*parts, flush=True)


def seconds(text):
    days, _, rest = text.rpartition("-")
    total = 0.0
    for part in rest.split(":"):
        total = total * 60 + float(part)
    return total + (int(days) * 86400 if days else 0)


def ps():
    found = {}
    text = subprocess.run(["/bin/ps", "-Axo", "pid=,time=,rss=,comm="], capture_output=True, text=True).stdout
    for line in text.splitlines():
        pid, used, rss, path = line.split(None, 3)
        found[int(pid)] = (group(path), seconds(used), int(rss) / 1024)
    return found


def group(path):
    if any(path.removeprefix("/private").startswith(str(one).removeprefix("/private")) for one in APPS.values()):
        return "Recall:" + path.rsplit("/", 1)[-1]
    return path.rsplit("/", 1)[-1].strip("()")


def top():
    text = subprocess.run(["/usr/bin/top", "-l", "1", "-stats", "pid,idlew,mem,command"], capture_output=True, text=True).stdout
    found = {}
    for line in text.split("PID", 1)[-1].splitlines()[1:]:
        parts = line.split()
        if len(parts) < 4 or not parts[0].rstrip("*-+").isdigit():
            continue
        size = parts[2].rstrip("+-")
        scale = {"B": 1 / 1048576, "K": 1 / 1024, "M": 1, "G": 1024}.get(size[-1:], 0)
        try:
            found[int(parts[0].rstrip("*-+"))] = (int(parts[1].rstrip("+-")), float(size[:-1] or 0) * scale)
        except ValueError:
            continue
    return found


def usage(pid):
    info = RusageInfoV6()
    if libproc.proc_pid_rusage(pid, RUSAGE_INFO_V6, ctypes.byref(info)) != 0:
        return None
    return info


class Meter:
    def __init__(self):
        self.last = ps()
        self.names = {pid: row[0] for pid, row in self.last.items()}
        self.top = top()
        self.use = {pid: usage(pid) for pid, row in self.last.items() if row[0].startswith("Recall:")}
        self.cpu, self.wakes, self.extra = collections.Counter(), collections.Counter(), collections.Counter()
        self.peak, self.memory = collections.Counter(), {}
        self.began = time.time()

    def tick(self):
        now = ps()
        for pid, (name, used, rss) in now.items():
            before = self.last.get(pid)
            self.cpu[name] += max(0, used - before[1]) if before and before[0] == name else used
            self.names[pid] = name
        self.last = now
        held = 0
        for pid, (name, _, _) in now.items():
            if not name.startswith("Recall:"):
                continue
            info = usage(pid)
            if info is None:
                continue
            old = self.use.get(pid)
            for key, field in (("written", "ri_diskio_byteswritten"), ("logical", "ri_logical_writes"), ("idle", "ri_pkg_idle_wkups"), ("interrupt", "ri_interrupt_wkups"), ("energy", "ri_energy_nj")):
                self.extra[key] += getattr(info, field) - (getattr(old, field) if old else 0)
            self.extra["precise"] += ((info.ri_user_time + info.ri_system_time) - ((old.ri_user_time + old.ri_system_time) if old else 0)) * TICKS_TO_SECONDS
            self.use[pid] = info
            self.peak["max:" + name] = max(self.peak["max:" + name], info.ri_lifetime_max_phys_footprint / 1048576)
            size = info.ri_phys_footprint / 1048576
            held += size
            self.memory[name] = size
            self.peak[name] = max(self.peak[name], size)
        self.peak["Recall"] = max(self.peak["Recall"], held)
        self.memory["Recall"] = held

    def close(self):
        self.tick()
        after = top()
        for pid, (wakes, size) in after.items():
            name = self.names.get(pid)
            if name:
                self.wakes[name] += max(0, wakes - self.top.get(pid, (0, 0))[0])
                if name in SYSTEM or name in READ:
                    self.memory[name] = self.memory.get(name, 0) + size
        return time.time() - self.began


def spawn(*command, **options):
    return subprocess.Popen(command, stdin=subprocess.DEVNULL, start_new_session=True, **options)


def pages():
    folder = work / "site"
    folder.mkdir()
    r = random.Random(5)
    words = (HERE / "hour.swift").read_text().split('let words = "')[1].split('"')[0].split()
    text = lambda n: " ".join(r.choice(words) for _ in range(n)).capitalize() + "."
    for page in range(12):
        parts = [f"<h1>{text(6)}</h1>"]
        for part in range(14):
            parts.append(f"<h2>{text(5)}</h2>" + "".join(f"<p>{text(45)} <a href='page{r.randrange(12)}.html'>{text(3)}</a></p>" for _ in range(3)))
            if part % 3 == 0:
                color = f"hsl({r.randrange(360)} 60% 55%)"
                parts.append(f"<svg width=640 height=220><rect width=640 height=220 fill='{color}'/><circle cx={r.randrange(600)} cy=110 r=80 fill=white /></svg>")
            if part % 5 == 0:
                parts.append("<table border=1>" + "".join(f"<tr><td>{text(2)}</td><td>{r.randrange(9999)}</td><td>{text(4)}</td></tr>" for _ in range(12)) + "</table>")
        (folder / f"page{page}.html").write_text(f"<!doctype html><meta charset=utf-8><title>{text(4)}</title><style>body{{font:16px/1.5 system-ui;max-width:760px;margin:2em auto}}</style>{''.join(parts)}")
    return folder


def ready_stage():
    site = pages()
    log = open(work / "site.log", "w")
    server = spawn("/usr/bin/python3", "-u", "-m", "http.server", "0", "--bind", "127.0.0.1", "--directory", str(site), stdout=log, stderr=log)
    for _ in range(50):
        found = (work / "site.log").read_text()
        if " port " in found:
            break
        time.sleep(0.2)
    port = found.split(" port ")[1].split()[0]
    script = work / "build.command"
    script.write_text(f"""#!/bin/bash
n=0
while true; do
  if [ -e '{FLAG}' ]; then
    n=$((n + 1))
    echo "[$n] Compiling Module$((n * 7 % 90)) Source$((RANDOM % 400)).swift took $((RANDOM % 900)) ms"
    [ $((n % 25)) = 0 ] && echo "warning: value $RANDOM was never used in step $n"
    sleep 0.4
  else
    sleep 2
  fi
done
""")
    script.chmod(0o755)
    note = work / "note.txt"
    note.write_text("Planning notes\n\n")
    return server, f"http://127.0.0.1:{port}", script, note


def pids(name):
    return {pid for pid, row in ps().items() if row[0] == name}


def open_apps(base, script, note):
    subprocess.run(["/usr/bin/open", "-a", "Terminal", str(script)])
    if plan not in ("speech", "launch-sound"):
        subprocess.run(["/usr/bin/open", "-a", "Safari", base + "/page0.html"])
    subprocess.run(["/usr/bin/open", "-a", "TextEdit", str(note)])
    time.sleep(12)


def end(pid):
    try:
        os.kill(pid, signal.SIGTERM)
        for _ in range(20):
            time.sleep(0.5)
            os.kill(pid, 0)
        os.kill(pid, signal.SIGKILL)
    except ProcessLookupError:
        pass


def close_apps(before):
    for name in ("Meeting", "TextEdit", "Safari", "Terminal"):
        for pid in pids(name) - before:
            end(pid)


class Recall:
    def __init__(self, arm, index):
        self.home = work / f"{index}-{arm}"
        for name in ("data",):
            (self.home / name).mkdir(parents=True)
        if arm == "owner":
            config = self.home / "data/config.json"
            config.write_text(json.dumps({"claudeHiddenBundleIDs": ["com.apple.Terminal"], "claudeHiddenHosts": ["example.com"]}))
            config.chmod(0o600)
        self.arm = arm
        self.env = dict(os.environ, RECALL_DATA_DIR=str(self.home / "data"), RECALL_MODELS_DIR=str(work / "models"), RECALL_KEYCHAIN_SERVICE=f"hourtest.{os.getpid()}.{index}")
        self.process = subprocess.Popen([str(app / "Contents/MacOS/RecallApp")], env=self.env, stdin=subprocess.DEVNULL, stdout=open(self.home / "app.log", "w"), stderr=subprocess.STDOUT)
        threading.Thread(target=self.process.wait, daemon=True).start()
        time.sleep(8)
        for title in ("Start recording", "Done"):
            say(" ", subprocess.run([HOUR, "press", str(self.process.pid), title], capture_output=True, text=True).stdout.strip())
            time.sleep(3)
        if arm == "sound":
            say(" ", self.command("call-mode", "on"))
        if arm == "paused":
            say(" ", self.command("pause"))
        if arm in ("steady", "text", "owner"):
            file = self.home / "data/control.json"
            state = json.loads(file.read_text())
            if arm != "text":
                state["visualTrial"] = {"steadySampling": True, "keepUnreadAddressLocally": False}
            else:
                state["visualRecordEnabled"] = False
            part = file.with_suffix(".part")
            part.write_text(json.dumps(state))
            part.chmod(0o600)
            part.replace(file)
        time.sleep(4)
        state = json.loads((self.home / "data/app-status.json").read_text()).get("state")
        if state != ("paused" if arm == "paused" else "recording"):
            self.status()
            self.stop()
            raise SystemExit(f"NOT RECORDING: {state}")

    def command(self, *parts):
        try:
            return subprocess.run([str(app / "Contents/MacOS/recall"), *parts], env=self.env, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=30).stdout.strip()[:300]
        except subprocess.TimeoutExpired:
            return "TIMED OUT " + " ".join(parts)

    def status(self):
        try:
            state = json.loads((self.home / "data/app-status.json").read_text())
        except (OSError, ValueError) as error:
            return say("  STATUS none", error)
        say("  STATUS", json.dumps({key: state.get(key) for key in ("state", "message", "accessibilityTrusted", "screenRecording", "microphone")}))
        for line in state.get("sources") or []:
            say("   ", line.replace("\n", " ")[:260])
        size = lambda name: sum(f.stat().st_size for f in (self.home / "data").rglob("*") if f.is_file() and name(f)) / 1048576
        say(f"  DISK total_mb {size(lambda f: True):.1f} database_mb {size(lambda f: '.db' in f.name):.1f}")

    def stop(self):
        say(" ", self.command("quit"))
        try:
            self.process.wait(15)
        except subprocess.TimeoutExpired:
            say("  Recall did not quit, stopping it")
            self.process.kill()
            self.process.wait()
        text = (self.home / "app.log").read_text(errors="replace").strip()
        if text:
            say("  APPLOG", text[-300:].replace("\n", " | "))


def report(arm, index, block, part, meter, length):
    rate = lambda used: round(used / length * 100, 3)
    named = {name: rate(used) for name, used in meter.cpu.items() if name in SYSTEM or name in READ or name.startswith("Recall:")}
    other = {name: rate(used) for name, used in meter.cpu.most_common(40) if name not in named and rate(used) >= 0.3}
    keep = lambda table, digits: {name: round(value, digits) for name, value in table.items() if value}
    say("ROW", json.dumps({
        "arm": arm, "n": index, "block": block, "part": part, "s": round(length, 1), "cpu": keep(named, 3), "other": dict(list(other.items())[:8]),
        "wakes": {name: round(count / length, 1) for name, count in meter.wakes.items() if count and (name in SYSTEM or name in READ or name.startswith("Recall:"))},
        "recall": keep({key: value / (1048576 if key in ("written", "logical") else 1) for key, value in meter.extra.items()}, 3),
        "mem": keep(meter.memory, 0), "peak": keep(meter.peak, 0),
    }, separators=(",", ":")))


def measure(arm, index, block, length, base):
    drive = subprocess.Popen([HOUR, "drive", block, str(length), base, FLAG, MEETING], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, text=True)
    parts = [("settling", 40), ("resting", length - 40)] if block == "nobody" else [("all", length)]
    began, due = time.time(), 0
    for name, span in parts:
        due += span
        meter = Meter()
        while time.time() - began < due - 5:
            time.sleep(5)
            meter.tick()
        time.sleep(max(0, began + due - time.time()))
        report(arm, index, block, name, meter, meter.close())
    out, _ = drive.communicate(timeout=60)
    say(" ", out.strip())


def session(arm, index, minutes):
    global app
    app = APPS.get(arm, APPS["after"])
    say(f"ARM {arm} {index} at {int(time.time())}")
    before = set(ps())
    server, base, script, note = stage
    note.write_text("Planning notes\n\n")
    open_apps(base, script, note)
    recall = Recall(arm, index) if arm != "none" else None
    if index == 0:
        say(subprocess.run([HOUR, "windows"], capture_output=True, text=True).stdout.strip()[:1500])
    time.sleep(10)
    for block, weight in BLOCKS:
        measure(arm, index, block, minutes(block, weight), base)
        if recall and recall.process.poll() is not None:
            say("  RECALL ENDED", recall.process.returncode)
            break
    if recall:
        recall.status()
        recall.stop()
    if arm in ("none", "sound") and (work / "meeting.log").exists():
        say("  MEETING", (work / "meeting.log").read_text().strip())
    close_apps(before)
    time.sleep(8)


short = lambda block, weight: 140 if block == "nobody" else 120
whole = lambda block, weight: weight * 60
smoke = lambda block, weight: 60 if block == "nobody" else 25
talk = lambda block, weight: {"call": 300, "nobody": 160}.get(block, 90)
PLANS = {
    "launch": [(arm, whole) for arm in ("none", "default", "owner")],
    "launch-r": [(arm, whole) for arm in ("owner", "default", "none")],
    "launch-sound": [(arm, whole) for arm in ("default", "sound")],
    "launch-smoke": [("owner", smoke), ("default", smoke)],
    "pair": [(arm, short) for arm in ("before", "after", "after", "before")],
    "pair-r": [(arm, short) for arm in ("after", "before", "before", "after")],
    "count": [("after", whole)],
    "speech": [(arm, talk) for arm in ("none", "sound", "default", "default", "sound", "none")],
    "smoke": [("default", smoke), ("sound", smoke), ("steady", smoke), ("none", smoke)],
    "short": [(arm, short) for arm in ("none", "default", "sound", "steady", "steady", "sound", "default", "none")],
    "again": [(arm, short) for arm in ("default", "none", "steady", "sound", "sound", "steady", "none", "default")],
    "why": [(arm, short) for arm in ("none", "default", "text", "paused", "paused", "text", "default", "none")],
    "full": [("none", whole), ("default", whole), ("none", short), ("default", short)],
    "full-r": [("default", whole), ("none", whole), ("default", short), ("none", short)],
}

stage = ready_stage()
try:
    say("PLAN", plan, "COMMIT", commit, subprocess.run([HOUR, "access"], capture_output=True, text=True).stdout.strip())
    say("PREPARE")
    first = Recall("prepare", 99)
    began = time.time()
    voice = work / "voice.wav"
    try:
        done = subprocess.run([str(app / "Contents/MacOS/recall"), "transcribe", str(voice)], env=first.env, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=600)
        say(f"  TRANSCRIBE exit {done.returncode} seconds {time.time() - began:.0f} {(done.stdout + done.stderr).strip()[-200:]!r}")
    except subprocess.TimeoutExpired:
        say("  TRANSCRIBE TIMED OUT")
    first.status()
    first.stop()
    for index, (arm, minutes) in enumerate(PLANS[plan]):
        session(arm, index, minutes)
    say("HOUR DONE")
finally:
    stage[0].terminate()
