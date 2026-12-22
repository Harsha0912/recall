import ctypes, fcntl, json, os, pathlib, signal, struct, subprocess, sys, threading, time

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parents[1] / "scripts"))
from measure_resources import RUSAGE_INFO_V6, RusageInfoV6, libproc

work, plan = pathlib.Path(sys.argv[1]), sys.argv[2]
APP = work / "Recall.app"
HANDS, TOOL = str(work / "hands"), str(work / "tool")
GB = 1_000_000_000
MODEL = {"PERF_MODEL": "minishlab/potion-base-8M@bf8b0566", "PERF_DIMENSIONS": "256"}
problems = []


def say(*parts):
    print(*parts, flush=True)


def run(*command, limit=60, env=None):
    try:
        done = subprocess.run([str(c) for c in command], stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=limit, env=env)
        return (done.stdout + done.stderr).strip()
    except subprocess.TimeoutExpired:
        return f"TIMED OUT after {limit}s"


def expect(name, good, note=""):
    say("  PASS" if good else "  FAIL", name, note)
    if not good:
        problems.append(name)


class Disk:
    def __init__(self, folder, name="disk"):
        self.folder, self.file, self.keep = folder, folder / "filler", None

    def free(self):
        info = os.statvfs(self.folder)
        return info.f_bavail * info.f_frsize

    def grow(self, size):
        fd = os.open(self.file, os.O_RDWR | os.O_CREAT, 0o600)
        try:
            at = os.fstat(fd).st_size
            fcntl.fcntl(fd, 42, struct.pack("=Iiqqq", 4, 3, 0, size, 0))
            os.ftruncate(fd, at + size)
        finally:
            os.close(fd)

    def leave(self, size):
        self.relax()
        if self.free() < size and self.file.exists():
            os.truncate(self.file, max(0, self.file.stat().st_size - (size - self.free())))
            time.sleep(1)
        piece = max(0, self.free() - size)
        while piece > 32 << 20 and self.free() - size > 32 << 20:
            try:
                self.grow(min(piece, self.free() - size))
            except OSError:
                piece //= 2
        say(f"  DISK free {self.free() / GB:.2f} GB")

    def full(self):
        self.leave(0)
        self.keep = threading.Event()

        def top_up(stop):
            fd = os.open(self.folder / "small-filler", os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
            while not stop.is_set():
                for size in (1 << 20, 1 << 16, 4096):
                    try:
                        while os.write(fd, os.urandom(size)) == size:
                            pass
                    except OSError:
                        pass
                time.sleep(0.2)
            os.close(fd)

        threading.Thread(target=top_up, args=(self.keep,), daemon=True).start()
        took = until(40, self.refuses)
        say(f"  DISK free {self.free()} bytes, full after {took} s")
        if took is None:
            raise SystemExit("THE DISK DID NOT FILL")

    def refuses(self):
        probe = self.folder / "probe"
        try:
            with open(probe, "wb") as out:
                out.write(os.urandom(4096))
                out.flush()
                os.fsync(out.fileno())
            return False
        except OSError:
            return True
        finally:
            probe.unlink(missing_ok=True)

    def relax(self):
        if self.keep:
            self.keep.set()
            self.keep = None
            time.sleep(1)
        (self.folder / "small-filler").unlink(missing_ok=True)


class Recall:
    count = 0

    def __init__(self, data, kind):
        Recall.count += 1
        self.data, self.kind = data, kind
        self.log = work / f"app-{Recall.count}.log"
        self.env = dict(os.environ, RECALL_DATA_DIR=str(data), RECALL_MODELS_DIR=str(work / "models"), RECALL_KEYCHAIN_SERVICE=f"smallmac.{os.getpid()}.{data.name}")
        self.process, self.shown = None, set()

    def keys(self):
        out = run(APP / "Contents/MacOS/RecallApp", env=dict(self.env, SMALLMAC_KEYS="1", DYLD_INSERT_LIBRARIES=str(work / "key.dylib")))
        say(" ", out)
        if "KEYS 0 0" not in out:
            raise SystemExit("NO KEYS")

    def open(self, wait=8):
        self.process = subprocess.Popen([str(APP / "Contents/MacOS/RecallApp")], env=self.env, stdin=subprocess.DEVNULL, stdout=open(self.log, "a"), stderr=subprocess.STDOUT)
        threading.Thread(target=self.process.wait, daemon=True).start()
        time.sleep(wait)
        run(HANDS, "front", "test.example.editor")

    def first(self):
        for title in ("Start recording", "Done"):
            say(" ", run(HANDS, "press", self.process.pid, title))
            time.sleep(3)
        if self.kind == "harsha":
            file = self.data / "control.json"
            state = json.loads(file.read_text())
            state["visualTrial"] = {"steadySampling": True, "keepUnreadAddressLocally": False}
            part = file.with_suffix(".part")
            part.write_text(json.dumps(state))
            part.chmod(0o600)
            part.replace(file)
        run(HANDS, "front", "test.example.editor")
        time.sleep(5)

    def command(self, *parts):
        return run(APP / "Contents/MacOS/recall", *parts, limit=30, env=self.env)[:400]

    def state(self):
        try:
            return json.loads((self.data / "app-status.json").read_text())
        except (OSError, ValueError) as error:
            return {"state": f"unreadable {error}"}

    def source(self, start):
        return next((line for line in self.state().get("sources") or [] if line.startswith(start)), "")

    def show(self, name):
        state = self.state()
        try:
            age = round(time.time() - (self.data / "app-status.json").stat().st_mtime)
        except OSError:
            age = -1
        say(f"  STATUS {name}: {state.get('state')} {state.get('message') or ''} age_s {age} saved {state.get('lastSavedAt')}")
        for line in state.get("sources") or []:
            if line not in self.shown:
                self.shown.add(line)
                say("   ", line.replace("\n", " ")[:240])
        seen = run(HANDS, "menu", self.process.pid)
        say("  " + seen.replace("\n", "\n  ")[:900])
        return seen

    def alive(self):
        return self.process.poll() is None

    def quit(self):
        began = time.time()
        say("  QUIT", self.command("quit"))
        try:
            self.process.wait(30)
        except subprocess.TimeoutExpired:
            pass
        if self.alive():
            say("  STILL RUNNING after 30 s")
            self.process.kill()
            self.process.wait()
            return False
        say(f"  ENDED {self.process.returncode} in {time.time() - began:.1f} s")
        return True

    def words(self):
        text = self.log.read_text(errors="replace").strip()
        if text:
            say("  APPLOG", text[-500:].replace("\n", " | "))


def until(limit, test):
    began = time.time()
    while time.time() - began < limit:
        if test():
            return round(time.time() - began, 1)
        time.sleep(1)
    return None


def open_app(name):
    run("/usr/bin/open", work / f"{name}.app")
    time.sleep(3)


def make(recall, days=23, a_day=3304):
    folder, kind = recall.data, recall.kind
    folder.mkdir(parents=True, exist_ok=True)
    folder.chmod(0o700)
    recall.keys()
    if kind != "harsha":
        return
    recall.open()
    recall.first()
    expect(f"{folder.name}: setup is saved", recall.state().get("state") == "recording")
    recall.quit()
    began = time.time()
    say(" ", run(TOOL, "gen", folder, days, a_day, limit=900, env=dict(os.environ, **MODEL))[-300:], f"wall {time.time() - began:.0f}")
    file = folder / "config.json"
    file.write_text(json.dumps({"claudeHiddenBundleIDs": ["test.Notes"], "claudeHiddenHosts": ["hidden.example.test"]}))
    file.chmod(0o600)


def check(recall, began, ended, name, allowed):
    out = run(TOOL, "check", recall.data, int(began), int(ended), limit=300)
    say(f"  {name}:", out.replace("\n", "\n  ")[:2500])
    line = next((l for l in out.splitlines() if l.startswith("CHECK")), "")
    if not line:
        return expect(f"{name}: history opens", False)
    if "LINES SEEN 0" in out:
        return expect(f"{name}: the check can read lines", False)
    expect(f"{name}: history is whole", "whole ok" in line)
    missing = int(line.rsplit(" ", 1)[1])
    if allowed is not None:
        expect(f"{name}: at most {allowed} lines missing", missing <= allowed, f"missing {missing}")
    return missing


def disk_round(kind, folder, disk, quick=False):
    say(f"ROUND {kind} at {int(time.time())}")
    recall = Recall(folder / kind, kind)
    open_app("Editor")
    make(recall)
    recall.open()
    recall.first()
    video = lambda: recall.source("Visual record:")
    held = lambda: "low disk space" in video() and "stopped" in video()
    going = lambda: recall.state().get("state") == "recording" and not held()
    good = time.time()
    expect(f"{kind}: records", until(60, going) is not None)
    time.sleep(60)
    recall.show("20 GB free")
    say("STAGE 7 GB")
    disk.leave(7 * GB)
    time.sleep(20)
    recall.show("7 GB free")
    expect(f"{kind}: still records pictures at 7 GB", not held())
    say("STAGE 4.5 GB")
    disk.leave(int(4.5 * GB))
    took = until(40, held)
    seen = recall.show("4.5 GB free")
    expect(f"{kind}: pictures stop below 5 GB", took is not None, f"after {took} s")
    if "Microphone Access Needed" in seen:
        say("  UNTESTED the words for limited, the missing microphone comes first")
    else:
        expect(f"{kind}: menu says it's limited", "Recording Limited" in seen)
    expect(f"{kind}: icon says something is wrong", "Recall is recording." not in seen)
    time.sleep(30)
    say("STAGE 5.5 GB")
    disk.leave(int(5.5 * GB))
    time.sleep(15)
    expect(f"{kind}: pictures stay off at 5.5 GB", held())
    say("STAGE 7 GB again")
    disk.leave(7 * GB)
    took = until(60, going)
    recall.show("7 GB again")
    expect(f"{kind}: pictures go on by themselves", took is not None, f"after {took} s")
    time.sleep(40)
    say("STAGE full")
    disk.leave(int(4.5 * GB))
    time.sleep(8)
    disk.full()
    full = time.time()
    time.sleep(60)
    seen = recall.show("full, 1 minute")
    expect(f"{kind}: menu says something while full", any(word in seen for word in ("Limited", "Error", "Unavailable", "Review", "space")))
    asked = recall.command("pause")
    say("  PAUSE COMMAND WHILE FULL", asked)
    time.sleep(3)
    recall.show("after the pause command")
    say("  PAUSE IN THE MENU", run(HANDS, "choose", recall.process.pid, "Pause Recording"))
    time.sleep(5)
    seen = recall.show("after pause while full")
    say("  WINDOWS", run(HANDS, "texts", recall.process.pid)[:1500])
    paused = "Paused" in seen or "paused" in seen
    say("  RESUME IN THE MENU", run(HANDS, "choose", recall.process.pid, "Resume Recording"))
    time.sleep(3)
    say("  RESUME COMMAND WHILE FULL", recall.command("resume"))
    time.sleep(45)
    recall.show("full, 2 minutes")
    expect(f"{kind}: app still runs while full", recall.alive())
    expect(f"{kind}: pause in the menu works while full", paused)
    expect(f"{kind}: the pause command answers while full", bool(asked) and "TIMED OUT" not in asked)
    say("STAGE space again")
    disk.leave(12 * GB)
    freed = time.time()
    took = until(120, going)
    recall.show("space again")
    expect(f"{kind}: goes on by itself", took is not None, f"after {took} s")
    time.sleep(60)
    after = time.time()
    expect(f"{kind}: quits", recall.quit())
    check(recall, good + 15, full - 10, f"{kind} before full", 8)
    check(recall, full, freed, f"{kind} while full", None)
    check(recall, freed + 60, after - 45, f"{kind} after space again", 2)
    say("STAGE start with a full disk")
    disk.full()
    recall.open(20)
    recall.show("started full")
    say("  WINDOWS", run(HANDS, "texts", recall.process.pid)[:1500])
    expect(f"{kind}: start on a full disk doesn't end the app", recall.alive())
    time.sleep(20)
    disk.leave(12 * GB)
    freed = time.time()
    took = until(120, going)
    recall.show("space after a full start")
    expect(f"{kind}: starts recording by itself", took is not None, f"after {took} s")
    time.sleep(60)
    end = time.time()
    say("STAGE quit on a full disk")
    disk.full()
    time.sleep(10)
    recall.show("full again")
    expect(f"{kind}: quits on a full disk", recall.quit())
    disk.leave(12 * GB)
    check(recall, freed + 60, end - 10, f"{kind} after a full start", 2)
    recall.words()
    if quick:
        first_start(folder, disk)
    run("/usr/bin/pkill", "-x", "Editor")


def first_start(folder, disk):
    say("STAGE very first start on a full disk")
    recall = Recall(folder / "new-person", "fresh")
    recall.data.mkdir(mode=0o700)
    recall.keys()
    disk.full()
    recall.open(20)
    recall.show("first start, full")
    say("  WINDOWS", run(HANDS, "texts", recall.process.pid)[:1500])
    expect("first start: app stays open", recall.alive())
    for title in ("Start recording", "Done"):
        say(" ", run(HANDS, "press", recall.process.pid, title))
        time.sleep(4)
    say("  WINDOWS", run(HANDS, "texts", recall.process.pid)[:1500])
    recall.show("first start, after Start recording")
    disk.leave(12 * GB)
    going = lambda: recall.state().get("state") == "recording"
    took = until(50, going)
    say("  BY ITSELF", f"after {took} s" if took is not None else "no")
    if took is None:
        say("  RETRY", run(HANDS, "choose", recall.process.pid, "Retry"))
        time.sleep(10)
        for title in ("Start recording", "Done"):
            say(" ", run(HANDS, "press", recall.process.pid, title))
            time.sleep(4)
        took = until(30, going)
    recall.show("first start, space again")
    expect("first start: records once there is space", took is not None)
    recall.quit()
    recall.words()


def disk_plan(kinds):
    folder = work / "disk"
    folder.mkdir()
    image = work / "small.sparseimage"
    say(run("/usr/bin/hdiutil", "create", "-size", "24g", "-type", "SPARSE", "-fs", "APFS", "-volname", "SmallMac", image, limit=120)[-200:])
    say(run("/usr/bin/hdiutil", "attach", "-nobrowse", "-owners", "on", "-mountpoint", folder, image, limit=120)[-200:])
    disk = Disk(folder)
    say(f"  DISK free {disk.free() / GB:.2f} GB")
    for kind in kinds:
        disk_round(kind, folder, disk, quick=kind == "fresh")
        disk.leave(20 * GB)


def trial_plan():
    folder = work / "disk"
    folder.mkdir()
    image = work / "small.sparseimage"
    say(run("/usr/bin/hdiutil", "create", "-size", "24g", "-type", "SPARSE", "-fs", "APFS", "-volname", "SmallMac", image, limit=120)[-200:])
    say(run("/usr/bin/hdiutil", "attach", "-nobrowse", "-owners", "on", "-mountpoint", folder, image, limit=120)[-200:])
    disk = Disk(folder)
    recall = Recall(folder / "trial", "harsha")
    open_app("Editor")
    make(recall, 1, 300)
    recall.open()
    recall.first()
    good = time.time()
    time.sleep(45)
    recall.show("trial start")
    held = lambda: "stopped" in recall.source("Visual record:")
    expect("trial: records", recall.state().get("state") == "recording" and not held())
    disk.leave(int(4.5 * GB))
    expect("trial: pictures stop", until(40, held) is not None)
    time.sleep(5)
    seen = recall.show("4.5 GB free")
    expect("trial: menu can be read", "ICON" in seen and "Quit Recall" in seen)
    disk.full()
    full = time.time()
    time.sleep(20)
    recall.show("full")
    say("  WINDOWS", run(HANDS, "texts", recall.process.pid)[:600])
    disk.leave(12 * GB)
    expect("trial: goes on", until(90, lambda: recall.state().get("state") == "recording" and not held()) is not None)
    time.sleep(30)
    expect("trial: quits", recall.quit())
    check(recall, good + 15, full - 10, "trial before full", 8)
    disk.full()
    recall.open(20)
    recall.show("started full")
    disk.leave(12 * GB)
    took = until(120, lambda: recall.state().get("state") == "recording")
    recall.show("space after a full start")
    expect("trial: starts recording by itself after a full start", took is not None, f"after {took} s")
    recall.quit()
    recall.words()
    server, port = pages()
    say("  PAGES port", port > 0, "SWAP", swap())
    server.terminate()
    open_app("Meeting")
    builds = Builds()
    time.sleep(25)
    builds.end()
    say("  BUILDS", builds.done, "MEETING", (work / "meeting.log").read_text().strip())
    expect("trial: builds and call are counted", builds.done > 0)
    hog = subprocess.Popen([HANDS, "hog", "2048"], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, text=True)
    line = hog.stdout.readline().strip()
    hog.kill()
    expect("trial: memory can be locked", "locked true" in line, line)


def startup_plan():
    disk = Disk(work)
    say(f"  STARTUP DISK free {disk.free() / GB:.2f} GB")
    recall = Recall(work / "fresh", "fresh")
    open_app("Editor")
    make(recall)
    recall.open()
    recall.first()
    good = time.time()
    time.sleep(60)
    recall.show("before")
    timer = threading.Timer(240, lambda: (disk.relax(), disk.file.unlink(missing_ok=True)))
    timer.start()
    try:
        disk.leave(int(4.5 * GB))
        time.sleep(20)
        recall.show("startup disk 4.5 GB")
        disk.full()
        full = time.time()
        time.sleep(75)
        seen = recall.show("startup disk full")
    finally:
        disk.relax()
        disk.file.unlink(missing_ok=True)
        timer.cancel()
    freed = time.time()
    say(f"  DISK free {disk.free() / GB:.2f} GB")
    expect("startup: menu says something while full", any(word in seen for word in ("Limited", "Error", "Unavailable", "Review", "space")))
    took = until(120, lambda: recall.state().get("state") == "recording" and "stopped" not in recall.source("Visual record:"))
    recall.show("startup disk has space again")
    expect("startup: goes on by itself", took is not None, f"after {took} s")
    time.sleep(60)
    after = time.time()
    expect("startup: quits", recall.quit())
    check(recall, good + 15, full - 10, "startup before full", 8)
    check(recall, full, freed, "startup while full", None)
    check(recall, freed + 60, after - 45, "startup after", 1)
    recall.words()


def pages():
    folder = work / "site"
    folder.mkdir()
    for n in range(24):
        rows = "".join(f"<tr><td>{n * 100 + i}</td><td>Order {i} moved to week {i % 52}</td><td>{'supplier note ' * (3 + i % 5)}</td></tr>" for i in range(500))
        (folder / f"page{n}.html").write_text(f"""<!doctype html><meta charset=utf-8><title>Orders {n}</title><style>body{{font:15px system-ui}}#b{{height:60px;width:60px;background:#c62;position:relative}}</style><h1>Orders {n}</h1><div id=b></div><table>{rows}</table><script>
const keep=[];for(let i=0;i<6;i++){{const a=new Float64Array(1<<20);for(let j=0;j<a.length;j++)a[j]=Math.random();keep.push(a)}}
let t=0;setInterval(()=>{{t++;document.getElementById('b').style.left=(t%200)+'px';keep[t%6][t%1000]+=1}},50)</script>""")
    log = open(work / "site.log", "w")
    server = subprocess.Popen(["/usr/bin/python3", "-u", "-m", "http.server", "0", "--bind", "127.0.0.1", "--directory", str(folder)], stdin=subprocess.DEVNULL, stdout=log, stderr=log)
    until(15, lambda: " port " in (work / "site.log").read_text())
    return server, int((work / "site.log").read_text().split(" port ")[1].split()[0])


class Builds:
    def __init__(self):
        self.source = work / "unit.swift"
        body = "\n".join(f"struct Row{i} {{ var a = {i}, b = \"r{i}\"; func total(_ x: [Int]) -> Int {{ x.map {{ $0 * a + b.count }}.filter {{ $0 % 3 != 1 }}.reduce(0, +) }} }}" for i in range(700))
        self.source.write_text("import Foundation\n" + body)
        self.done, self.stop = 0, threading.Event()
        self.threads = [threading.Thread(target=self.work, args=(n,), daemon=True) for n in range(4)]
        for thread in self.threads:
            thread.start()

    def work(self, n):
        while not self.stop.is_set():
            code = subprocess.run(["/usr/bin/xcrun", "swiftc", "-O", "-parse-as-library", "-module-name", f"Unit{n}", "-c", str(self.source), "-o", str(work / f"unit{n}.o")], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode
            if code == 0 and not self.stop.is_set():
                self.done += 1

    def end(self):
        self.stop.set()
        for thread in self.threads:
            thread.join(120)


def recall_use():
    cpu, memory = 0.0, 0.0
    for line in run("/bin/ps", "-Axo", "pid=,time=,comm=").splitlines():
        pid, used, path = line.split(None, 2)
        if "/Recall.app/" not in path:
            continue
        total = 0.0
        for part in used.replace("-", ":").split(":"):
            total = total * 60 + float(part)
        cpu += total
        info = RusageInfoV6()
        if libproc.proc_pid_rusage(int(pid), RUSAGE_INFO_V6, ctypes.byref(info)) == 0:
            memory += info.ri_phys_footprint / 1048576
    return cpu, memory


def swap():
    return float(run("/usr/sbin/sysctl", "-n", "vm.swapusage").split("used = ")[1].split("M")[0])


def way_plan(arms):
    hog = subprocess.Popen([HANDS, "hog", "2048"], stdin=subprocess.DEVNULL)
    server, port = pages()
    time.sleep(5)
    say("PREPARE")
    folders, results = {}, []
    for kind in ("fresh", "harsha"):
        recall = Recall(work / "way" / kind, kind)
        make(recall)
        recall.open()
        recall.first()
        if kind == "fresh":
            say("  TRANSCRIBE", run(APP / "Contents/MacOS/recall", "transcribe", work / "voice.wav", limit=600, env=recall.env)[-160:])
        else:
            time.sleep(45)
        recall.show(f"prepare {kind}")
        recall.quit()
        folders[kind] = recall.data
    for n in range(24):
        run("/usr/bin/open", "-a", "Safari", f"http://127.0.0.1:{port}/page{n}.html")
        time.sleep(0.7)
    time.sleep(20)
    for index, arm in enumerate(arms):
        open_app("Meeting")
        open_app("Editor")
        recall = None
        if arm != "none":
            recall = Recall(folders["harsha" if arm == "harsha" else "fresh"], arm)
            recall.env["RECALL_KEYCHAIN_SERVICE"] = f"smallmac.{os.getpid()}.{recall.data.name}"
            recall.open(10)
            say(" ", recall.command("call-mode", "on" if arm == "call" else "off"))
        run(HANDS, "front", "test.example.editor")
        time.sleep(10)
        builds = Builds()
        time.sleep(10)
        frames = lambda: [int(v) for v in (work / "meeting.log").read_text().split()[1::2][:3]]
        first, made, swapped, (cpu, _), began = frames(), builds.done, swap(), recall_use(), time.time()
        most, levels = 0.0, []
        while time.time() - began < 130:
            time.sleep(4)
            most = max(most, recall_use()[1])
            levels.append(int(run("/usr/sbin/sysctl", "-n", "kern.memorystatus_vm_pressure_level") or 0))
        length = time.time() - began
        last, used = frames(), recall_use()
        row = {"arm": arm, "n": index, "builds_min": round((builds.done - made) / length * 60, 1), "frames_s": round((last[0] - first[0]) / length, 2), "late": last[1] - first[1], "worst_ms": last[2], "recall_cpu": round((used[0] - cpu) / length * 100, 1), "recall_mb": round(used[1]), "recall_most_mb": round(most), "swap_mb": round(swap()), "swap_more": round(swap() - swapped), "pressure_most": max(levels), "pressured_share": round(sum(l > 1 for l in levels) / len(levels), 2)}
        ended = time.time()
        builds.end()
        if recall:
            recall.show(arm)
            expect(f"{arm} {index}: app still runs", recall.alive())
            expect(f"{arm} {index}: quits", recall.quit())
            row["missing"] = check(recall, began, ended, f"{arm} {index}", 2)
        say("ROW", json.dumps(row, separators=(",", ":")))
        results.append(row)
        for name in ("Meeting", "Editor"):
            run("/usr/bin/pkill", "-x", name)
        time.sleep(6)
    base = [r for r in results if r["arm"] == "none"]
    middle = lambda rows, key: sum(r[key] for r in rows) / len(rows)
    for arm in dict.fromkeys(arms):
        rows = [r for r in results if r["arm"] == arm]
        if arm != "none" and rows:
            slower = 100 - 100 * middle(rows, "builds_min") / max(0.01, middle(base, "builds_min"))
            frames = 100 - 100 * middle(rows, "frames_s") / max(0.01, middle(base, "frames_s"))
            expect(f"{arm}: builds at most 5% slower", slower <= 5, f"{slower:.1f}%")
            expect(f"{arm}: at most 2% fewer call frames", frames <= 2, f"{frames:.1f}%")
    hog.kill()
    server.terminate()


PLANS = {
    "trial": trial_plan,
    "disk-fresh": lambda: disk_plan(["fresh"]),
    "disk-harsha": lambda: disk_plan(["harsha"]),
    "startup": startup_plan,
    "way": lambda: way_plan(["none", "fresh", "call", "harsha", "harsha", "call", "fresh", "none"]),
    "way-r": lambda: way_plan(["harsha", "call", "fresh", "none", "none", "fresh", "call", "harsha"]),
}
say("PLAN", plan, run(HANDS, "access"))
try:
    PLANS[plan]()
finally:
    subprocess.run(["/usr/bin/pkill", "-x", "RecallApp"])
    subprocess.run(["/usr/bin/pkill", "-x", "Editor"])
    subprocess.run(["/usr/bin/pkill", "-x", "Meeting"])
say("FAILED", len(problems), *(f"[{p}]" for p in problems))
say("SMALL DONE")
