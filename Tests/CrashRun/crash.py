import collections, json, os, pathlib, random, re, signal, subprocess, sys, time

work, app, commit, plan, minutes = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), sys.argv[3], sys.argv[4], float(sys.argv[5])
WORK, HELPER, DISPLAY = str(work / "work"), str(work / "helper"), str(work / "display")
CLI, APP = str(app / "Contents/MacOS/recall"), str(app / "Contents/MacOS/RecallApp")
REPORTS = [pathlib.Path.home() / "Library/Logs/DiagnosticReports", pathlib.Path("/Library/Logs/DiagnosticReports")]
LIMIT = 2.0
seed = int(os.environ.get("CRASH_SEED") or int(time.time()))
pick = random.Random(seed)
history, problems, counts = collections.deque(maxlen=14), [], collections.Counter()
children, seen, watch_logs = [], set(), []
started_at = time.time()


def say(*parts):
    print(*parts, flush=True)


def problem(kind, text=""):
    problems.append(kind)
    say(f"PROBLEM {kind} at {time.time() - started_at:.0f} s {str(text)[:700]}")
    say("  LAST " + " > ".join(history))


def run(*command, limit=30, env=None):
    try:
        done = subprocess.run(command, env=env, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=limit)
        return done.returncode, (done.stdout + done.stderr).strip()
    except subprocess.TimeoutExpired:
        return None, f"no answer in {limit} s"


def spawn(*command, log=None):
    out = open(log, "w") if log else subprocess.DEVNULL
    child = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=out, stderr=out, start_new_session=True)
    children.append(child)
    return child


def reports():
    return {path for folder in REPORTS if folder.is_dir() for path in folder.iterdir() if path.suffix in (".ips", ".hang", ".spin", ".diag", ".crash")}


def read_reports(final=False):
    for path in sorted(reports() - seen):
        if path.name.startswith(".") and not final:
            continue
        seen.add(path)
        ours = "recall" in path.name.lower() or path.name.lower().startswith("perf")
        if not ours:
            counts["other report " + path.name.split("-")[0].split("_")[0]] += 1
            continue
        if path.suffix == ".diag":
            counts["macOS note about heavy use"] += 1
            wanted = ("Event:", "Action taken:", "Writes:", "Writes limit:", "CPU:", "CPU limit:", "Wakeups:", "Wakeups limit:", "Duration:")
            try:
                lines = path.read_text(errors="replace").splitlines()[:60]
            except OSError as error:
                lines = [f"Event: unreadable {error}"]
            say("  HEAVY USE", " | ".join(" ".join(line.split()) for line in lines if line.startswith(wanted))[:500])
            continue
        try:
            head, _, body = path.read_text(errors="replace").partition("\n")
            data = json.loads(body)
            thread = data["threads"][data.get("faultingThread", 0)]
            images = data.get("usedImages", [])
            frames = [f"{frame.get('symbol') or hex(frame.get('imageOffset', 0))} [{images[frame['imageIndex']].get('name', '?')}]" for frame in thread["frames"][:22]]
            kept = work / "stuck"
            kept.mkdir(exist_ok=True)
            (kept / path.name).write_bytes(path.read_bytes())
            problem("CRASH REPORT", f"{path.name} {json.dumps(data.get('exception'))} {json.dumps(data.get('termination'))} {json.dumps(data.get('asi'))}")
            for frame in frames:
                say("   ", frame[:210])
            for number, other in enumerate(data["threads"]):
                names = [f"{frame.get('symbol') or hex(frame.get('imageOffset', 0))} [{images[frame['imageIndex']].get('name', '?')}]" for frame in other["frames"]]
                if number != data.get("faultingThread") and any("RecallApp]" in name or "Audio" in name for name in names):
                    say(f"    THREAD {number} {other.get('name', '')} {other.get('queue', '')}")
                    for name in names[:14]:
                        say("     ", name[:170])
        except (ValueError, KeyError, IndexError, OSError) as error:
            problem("REPORT", f"{path.name} {error}")


def read_hangs(final=False):
    for log in watch_logs:
        text = pathlib.Path(log).read_text() if pathlib.Path(log).exists() else ""
        for line in text.splitlines():
            if (log, line) in seen:
                continue
            seen.add((log, line))
            if line.startswith("HANG"):
                problem("HANG", line)
            elif line.startswith("WATCHED"):
                counts["watched"] += 1
                worst.append(float(line.split("worst ")[1].split()[0]))
                if int(line.split("blind ")[1].split()[0]):
                    counts["watchers without access"] += 1
    for path in sorted(work.glob("hang-*.txt")):
        if path in seen or (not final and time.time() - path.stat().st_mtime < 3):
            continue
        seen.add(path)
        say(f"  SAMPLE {path.name}")
        show_sample(path)


def threads(path, most=170):
    text = path.read_text(errors="replace").split("Call graph:", 1)[-1].split("Total number in stack", 1)[0]
    groups, shown = [], 0
    for line in text.splitlines():
        if " Thread_" in line:
            groups.append([line])
        elif groups:
            groups[-1].append(line)
    for group in groups:
        ours = [line for line in group if "(in RecallApp)" in line]
        for line in [group[0], *ours[:3], *ours[3:][-5:], *group[1:][-3:]]:
            shown += 1
            if shown <= most:
                say("     ", line.strip(" +!:|")[:170])
    say(f"      {len(groups)} threads, {shown} lines")


def show_sample(path):
    lines = path.read_text(errors="replace").split("Call graph:", 1)[-1].splitlines()[1:]
    main = lines[: next((n for n, line in enumerate(lines[1:], 1) if " Thread_" in line), len(lines))]
    ours = [line for line in main if "(in RecallApp)" in line]
    for line in [*main[:1], *ours[:12], "   ...", *main[-6:]]:
        say("   ", line.strip(" +!:|")[:190])


worst = []


class Recall:
    def __init__(self, name, settings):
        self.home = work / name
        self.data = self.home / "data"
        self.data.mkdir(parents=True)
        self.data.chmod(0o700)
        self.env = dict(os.environ, RECALL_DATA_DIR=str(self.data), RECALL_MODELS_DIR=str(work / "models"), RECALL_KEYCHAIN_SERVICE=f"crashtest.{os.getpid()}.{name}", RECALL_TEST_HOOKS="1", RECALL_VIDEO_SEGMENT_SECONDS="30")
        if settings:
            file = self.data / "config.json"
            file.write_text(json.dumps(settings))
            file.chmod(0o600)
        self.process, self.memory, self.starts, self.old = None, [], 0, None
        self.held = False

    def start(self, wait=8, welcome=False):
        self.starts += 1
        self.log = self.home / f"app-{self.starts}.log"
        self.process = subprocess.Popen([APP], env=self.env, stdin=subprocess.DEVNULL, stdout=open(self.log, "w"), stderr=subprocess.STDOUT)
        log = str(work / f"watch-{self.home.name}-{self.starts}.log")
        watch_logs.append(log)
        spawn(HELPER, "watch", str(self.process.pid), str(LIMIT), str(work), log=log)
        time.sleep(wait)
        if wait >= 5 and not welcome:
            self.opened()

    def opened(self, limit=30):
        began = time.time()
        while time.time() - began < limit and self.alive():
            state = self.state()
            if state.get("pid") == self.process.pid and state.get("databaseOpen"):
                self.check_old()
                look_again_after_start(self)
                return
            time.sleep(0.5)
        if not self.alive():
            return
        state = self.state()
        problem("HISTORY NOT OPEN", json.dumps({key: state.get(key) for key in ("pid", "state", "message", "databaseOpen")}) + f" started {self.process.pid}")

    def remember_old(self):
        now = time.time()
        stamp = lambda days: time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now - days * 86400))
        self.range = [stamp(32), stamp(30)]
        self.whole = ["2020-01-01T00:00:00Z", stamp(1 / 6)]
        self.all = self.rows(*self.whole)
        self.old = self.rows(*self.range)
        say("  OLD ROWS", self.old, "between", *self.range, "all before the test", self.all)
        if not self.old or not self.old[0]:
            problem("NO OLD ROWS TO WATCH", self.old)

    def check_old(self):
        if not self.old:
            return
        now = self.rows(*self.range)
        counts["old rows checked"] += 1
        if now is None:
            problem("CANNOT COUNT OLD ROWS")
        elif now[0] != self.old[0]:
            problem("OLD HISTORY CHANGED", f"{self.old} is now {now}")
            self.old = now

    def check_all(self):
        if not self.old:
            return
        now = self.rows(*self.whole)
        say("  ALL OLD ROWS", self.all, "now", now)
        if not now or not self.all or now[0] != self.all[0]:
            problem("OLD HISTORY CHANGED", f"all {self.all} is now {now}")

    def cli(self, *parts, limit=60):
        code, text = run(CLI, *parts, limit=limit, env=self.env)
        if code is None:
            problem("NO ANSWER", "recall " + " ".join(parts))
        elif code < 0:
            problem("COMMAND CRASHED", f"recall {' '.join(parts)} signal {-code}")
        elif code:
            counts[f"exit {code}: recall {' '.join(parts[:3])}"] += 1
            if "did not answer" in text:
                problem("APP DID NOT ANSWER", f"recall {' '.join(parts)}: {text[-200:]}")
        return code, text

    def alive(self):
        return self.process is not None and self.process.poll() is None

    def ended(self, expected):
        code = self.process.returncode
        if not expected:
            tail = self.log.read_text(errors="replace").strip()[-500:].replace("\n", " | ")
            problem("ENDED BY ITSELF", f"code {code} {tail}")

    def quit(self, how="quit", limit=45):
        if not self.alive():
            self.ended(False)
            return
        began, asked, delivered, sampler, stopping = time.time(), None, True, None, []
        if how == "quit":
            asked = subprocess.Popen([CLI, "quit"], env=self.env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        elif how == "menu":
            delivered = menu(self, "Quit Recall", pressed=True)
        else:
            self.process.send_signal(signal.SIGKILL if how == "kill" else signal.SIGTERM)
        sampled, looks = None, [20, 40]
        while self.process.poll() is None and time.time() - began < limit and delivered:
            if asked and asked.poll() is not None and time.time() - began > 3:
                delivered = "not running" not in asked.stdout.read()
                asked = None
                continue
            if sampled is None and time.time() - began > 5:
                sampled = work / f"slow-quit-{self.process.pid}.txt"
                stopping = self.state().get("sources") or []
                sampler = spawn("/usr/bin/sample", str(self.process.pid), "1", "-file", str(sampled))
            if looks and time.time() - began > looks[0]:
                self.look(f"{how} after {looks.pop(0)} s")
            time.sleep(0.1)
        took = time.time() - began
        if sampler:
            try:
                sampler.wait(20)
            except subprocess.TimeoutExpired:
                sampler.kill()
        if not delivered:
            counts[f"{how} did not reach the app"] += 1
            self.process.send_signal(signal.SIGTERM)
            try:
                self.process.wait(limit)
            except subprocess.TimeoutExpired:
                problem("DID NOT QUIT", f"term after {how}, {limit} s")
                self.process.kill()
                self.process.wait()
        elif self.process.poll() is None:
            problem("DID NOT QUIT", f"{how} after {limit} s")
            if sampled and sampled.exists():
                show_sample(sampled)
            self.look(f"{how}, before the force-quit")
            self.force()
        elif took > 5:
            counts[f"slow quit by {how}"] += 1
            if took > 20:
                problem("SLOW QUIT", f"{how} {took:.1f} s")
            say(f"  SLOW QUIT by {how} {took:.1f} s, run {self.starts}, last {' > '.join(list(history)[-4:])}")
            if sampled and sampled.exists() and counts["slow quits shown"] < 4:
                counts["slow quits shown"] += 1
                show_sample(sampled)
        if asked:
            try:
                text = asked.communicate(timeout=30)[0]
                if took > 5:
                    say("  RECALL SAID", text.strip()[-300:].replace("\n", " | "))
            except subprocess.TimeoutExpired:
                problem("NO ANSWER", "recall quit")
                asked.kill()
        code = self.process.returncode or 0
        if how != "kill" and code < 0 and code not in (-signal.SIGKILL, -signal.SIGTERM):
            problem("CRASHED WHILE QUITTING", f"{how} signal {-code}")
        quits.append(took)
        for line in stopping if took > 5 else []:
            say("    AT 5 S", line.replace("\n", " ")[:200])
        quit_after_call(self, how, began, took)

    def processes(self, moment):
        pid = str(self.process.pid)
        for line in run("/bin/ps", "-axo", "pid,ppid,stat,wchan,etime,command")[1].splitlines():
            if pid in line.split()[:2] or any(name in line for name in ("index worker", "recall quit", "replayd", "WindowServer", "VTEncoder", "VTDecoder", "coreaudiod")):
                say(f"    PROCESS {moment}", line.strip()[:170])

    def look(self, label):
        folder = work / "stuck"
        folder.mkdir(exist_ok=True)
        pid, name = str(self.process.pid), f"{len(quits)}-{int(time.time())}"
        counts["looked at a stuck quit"] += 1
        say(f"  LOOK {label}, at {time.time():.1f}, {len(quits)} quits and kills before, pid {pid}, load {os.getloadavg()[0]:.1f}")
        self.processes("now")
        file = self.data / "app-status.json"
        if file.exists():
            say(f"    STATE written {time.time() - file.stat().st_mtime:.0f} s ago")
        for line in self.state().get("sources") or []:
            say("     ", line.replace("\n", " ")[:170])
        for line in [line for line in self.log.read_text(errors="replace").splitlines() if "QUITLOG" in line][-32:]:
            say("     ", line[:170])
        path = folder / f"sample-{name}.txt"
        run("/usr/bin/sample", pid, "1", "-file", str(path), limit=25)
        if path.exists():
            threads(path)
        for other in ("replayd", "WindowServer", "VTEncoderXPCService"):
            found = run("/usr/bin/pgrep", "-x", other)[1].split()
            if found:
                path = folder / f"{other}-{name}.txt"
                run("/usr/bin/sudo", "-n", "/usr/bin/sample", found[0], "1", "-file", str(path), limit=25)
        self.kernel(name)

    def kernel(self, name):
        dump = work / "stuck" / f"spindump-{name}.txt"
        code, text = run("/usr/bin/sudo", "-n", "/usr/sbin/spindump", str(self.process.pid), "1", "10", "-onlyTarget", "-file", str(dump), limit=60)
        say(f"    SPINDUMP {code} {dump.name if dump.exists() else text[-200:]}")
        return dump

    def force(self):
        self.process.kill()
        began = time.time()
        for moment in (1, 5, 30, 60):
            try:
                self.process.wait(max(0.1, moment - (time.time() - began)))
                say(f"  FORCE-QUIT worked after {time.time() - began:.1f} s")
                return
            except subprocess.TimeoutExpired:
                self.processes(f"{moment} s after the force-quit")
        self.held = True
        problem("FORCE-QUIT DID NOT END IT", "60 s")
        dump = self.kernel("held")
        for line in dump.read_text(errors="replace").splitlines()[:260] if dump.exists() else []:
            say("     ", line[:170])

    def state(self):
        try:
            return json.loads((self.data / "app-status.json").read_text())
        except (OSError, ValueError):
            return {}

    def rows(self, since=None, until="2040-01-01T00:00:00Z"):
        since = since or time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(started_at))
        code, text = self.cli("debug", "rows", "--from", since, "--to", until)
        found = [int(word) for word in text.replace(",", "").split() if word.isdigit()]
        return found if code == 0 and len(found) == 3 else None

    def footprint(self):
        text = run("/bin/ps", "-o", "rss=", "-p", str(self.process.pid))[1]
        return int(text) / 1024 if text.isdigit() else 0


    def handles(self):
        pid = str(self.process.pid)
        listed = run("/usr/sbin/lsof", "-nP", "-p", pid)[1].splitlines()
        files = [line for line in listed if len(line.split()) > 3 and line.split()[3][:1].isdigit()]
        media = sum("/media/" in line for line in files)
        return len(files), media, max(0, len(run("/bin/ps", "-M", "-p", pid)[1].splitlines()) - 1)


quits, calls, after_calls = [], [], collections.Counter()
DROPS = ("pause", "delete while open", "delete cut short")


def close_safari():
    run("/usr/bin/pkill", "-x", "Safari")
    for _ in range(20):
        if run("/usr/bin/pgrep", "-x", "Safari")[0] == 1:
            return
        time.sleep(0.25)
    counts["Safari stayed open in a call"] += 1


def audio_line(recall):
    return next((line for line in recall.state().get("sources") or [] if line.startswith("Audio:")), "no audio line")


def call_sound(recall, call):
    code, text = recall.cli("debug", "call-sound", str(call["on"]), str(call["off"] + 1))
    found = re.search(r"CLIPS (\d+) LAST ([\d.]+)", text)
    return (int(found[1]), float(found[2])) if code == 0 and found else None


def judge_call(recall, call, when):
    found = call_sound(recall, call)
    if found is None:
        verdict = "not readable"
    elif not found[0]:
        verdict = "no clip, computer sound was off" if "system off" in call["audio"] else "NO CLIP"
    elif found[1] >= call["closed"] - 1:
        verdict = "last clip saved"
    else:
        verdict = "LAST CLIP ENDS EARLY"
    dropped = [name for name in call["since"] if name in DROPS]
    if dropped and verdict in ("NO CLIP", "LAST CLIP ENDS EARLY"):
        verdict += ", maybe because of " + dropped[0]
    after = f", last clip ends {found[1] - call['closed']:+.1f} s from the end of the sound" if found and found[0] else ""
    say(f"  CALL SOUND {when}: {verdict}{after}, call open {call['closed'] - call['opened']:.0f} s, player {call['player']}, status in the call: {call['audio'][:120]}")
    return verdict


def quit_after_call(recall, how, began, took):
    if took > 5:
        say(f"  QUIT OVER 5 S by {how} {took:.1f} s, call mode off {began - calls[-1]['off']:.0f} s before" if calls else f"  QUIT OVER 5 S by {how} {took:.1f} s, no call before")
    if not calls:
        return
    call = calls[-1]
    near, slow = began - call["off"] <= 30, took > 5
    kind = "kill" if how == "kill" else "quit"
    if near:
        after_calls[f"{kind} within 30 s"] += 1
        if slow:
            after_calls[f"{kind} within 30 s over 5 s"] += 1
    if call.get("judged"):
        return
    call["judged"] = call["seen"] = True
    if not near and not slow:
        return
    call["asked"] = f"{how}, {began - call['off']:.0f} s after call mode"
    if kind == "kill" or recall.process.returncode < 0:
        call["again"], call["kind"] = True, "kill"
        return
    call["kind"] = "quit"
    verdict = judge_call(recall, call, f"after {how} {took:.1f} s, call mode off {began - call['off']:.1f} s before")
    after_calls[f"{kind} {verdict}"] += 1
    call["again"] = verdict != "last clip saved"


def look_again_after_start(recall):
    if calls and calls[-1].pop("again", False):
        after_calls[f"{calls[-1]['kind']}, next start: " + judge_call(recall, calls[-1], "at the start after " + calls[-1]["asked"])] += 1


def menu(recall, title, pressed=False):
    answer = run(HELPER, "menu", str(recall.process.pid), title)[1]
    if answer.endswith(" 0") or pressed and answer.startswith(f"MENU {title} "):
        counts[f"menu {title}"] += 1
        return True
    counts[f"menu {title} not reached"] += 1
    if counts[f"menu {title} not reached"] == 1:
        say("  MENU", title, answer[:200])
    return False


def resumed(recall):
    for state in ("wake", "unlock", "display-wake"):
        recall.cli("debug", "simulate", state)
    recall.cli("resume")


def health(recall, label):
    resumed(recall)
    recall.check_old()
    before, began = recall.rows(), time.time()
    text = pictures = None
    typed = []
    while time.time() - began < 170 and (text is None or pictures is None):
        run("/usr/bin/open", "-a", "TextEdit", str(work / "note.txt"))
        time.sleep(1)
        typed.append("check" + "".join(pick.choices("bcdfghjklmnpqrstvwxz", k=9)))
        run(HELPER, "type", f"{typed[-1]} budget garden ")
        time.sleep(7)
        now = recall.rows()
        if not (before and now):
            continue
        if text is None and any(word in recall.cli("search", "--mode", "keyword", "--kind", "screen", "--json", word)[1] for word in typed[-3:]):
            text = time.time() - began
        if pictures is None and now[1] > before[1]:
            pictures = time.time() - began
    after, state = recall.rows(), recall.state()
    memory = recall.footprint()
    recall.memory.append(memory)
    files, media, threads = recall.handles()
    shown = lambda seconds: "never" if seconds is None else f"{seconds:.0f} s"
    say(f"HEALTH {label} at {time.time() - started_at:.0f} s state {state.get('state')} new text after {shown(text)} new pictures after {shown(pictures)} rows {before} to {after} memory {memory:.0f} MB, open files {files} of them recordings {media}, threads {threads}, run {recall.starts}")
    if media > 12:
        problem("RECORDINGS LEFT OPEN", f"{media} of {files} open files")
    if threads > 150:
        problem("MANY THREADS", threads)
    failed = None
    if state.get("state") != "recording":
        failed = "NOT RECORDING"
    elif before is None or after is None:
        failed = "CANNOT COUNT ROWS"
    elif text is None:
        failed = "NO NEW TEXT"
    elif pictures is None:
        failed = "NO NEW PICTURES"
    if failed:
        problem(failed, json.dumps({key: state.get(key) for key in ("state", "message")}))
        say("  FRONT", run("/usr/bin/lsappinfo", "info", "-only", "name", run("/usr/bin/lsappinfo", "front")[1])[1][:120])
        for line in state.get("sources") or []:
            say("   ", line.replace("\n", " ")[:330])
    return state.get("message") != "screen locked"


def rate(recall):
    before = recall.rows()
    time.sleep(12)
    after = recall.rows()
    return [new - old for new, old in zip(after, before)] if before and after else None


def search(recall):
    if not menu(recall, "Search Recall"):
        return
    time.sleep(1)
    run(HELPER, "type", pick.choice(["budget garden", "supplier", "delivery office price", "health check", "zzqx"]))
    time.sleep(pick.uniform(0.2, 2))
    run(HELPER, "keys", pick.choice(["return", "down,down,return", "down,return"]))


def act(recall, name):
    if calls:
        if not calls[-1].get("seen") and time.time() - calls[-1]["off"] > 10 and not name.startswith("quit") and name != "delete cut short":
            calls[-1]["seen"] = True
            after_calls["no quit: " + judge_call(recall, calls[-1], f"before {name}, no quit yet")] += 1
        calls[-1]["since"].append(name)
    if name == "pause":
        recall.cli("pause")
        time.sleep(pick.choice([0, 0.05, 1, 4]))
        recall.cli("resume")
    elif name == "sleep":
        recall.cli("debug", "simulate", "sleep")
        time.sleep(pick.uniform(0, 4))
        recall.cli("debug", "simulate", "wake")
    elif name == "lock":
        recall.cli("debug", "simulate", "lock")
        time.sleep(pick.uniform(0, 4))
        recall.cli("debug", "simulate", "unlock")
    elif name == "screen off":
        recall.cli("debug", "simulate", "display-sleep")
        time.sleep(pick.uniform(0, 5))
        recall.cli("debug", "simulate", "display-wake")
    elif name == "display":
        spawn(DISPLAY, "add", str(pick.randint(2, 25)), log=str(work / "display.log"))
        time.sleep(pick.uniform(0.5, 5))
    elif name == "resolution":
        counts[run(DISPLAY, "mode", str(pick.randrange(100)))[1][:40]] += 1
    elif name == "call mode":
        call, player = {"since": []}, work / "meeting.log"
        player.unlink(missing_ok=True)
        run("/usr/bin/pkill", "-STOP", "-f", WORK + " drive")
        try:
            close_safari()
            call["on"] = time.time()
            recall.cli("call-mode", "on")
            run("/usr/bin/open", str(work / "Meeting.app"))
            call["opened"] = time.time()
            time.sleep(8 + pick.uniform(3, 25))
            call["audio"] = audio_line(recall)
            call["player"] = player.read_text().strip() if player.exists() else "no note"
            run("/usr/bin/pkill", "-x", "Meeting")
            call["closed"] = time.time()
            recall.cli("call-mode", "off")
            call["off"] = time.time()
        finally:
            run("/usr/bin/pkill", "-CONT", "-f", WORK + " drive")
        calls.append(call)
        counts["call: " + ("system recording" if "system recording" in call["audio"] else "system not recording")] += 1
    elif name == "search":
        search(recall)
        time.sleep(pick.uniform(0.5, 3))
        run(HELPER, "keys", "escape,escape")
    elif name == "settings":
        if not menu(recall, "Settings"):
            return
        time.sleep(1)
        run(HELPER, "keys", "down,down,down,down")
    elif name == "replay":
        if not menu(recall, "Replay Last"):
            return
        time.sleep(3)
        run(HELPER, "keys", "escape")
    elif name == "delete while open":
        search(recall)
        code, text = recall.cli("delete", "--last", pick.choice(["5m", "15m", "60m"]), "--yes", limit=180)
        counts[f"delete exit {code}"] += 1
        if code not in (0, None):
            say("  DELETE", code, text[-300:].replace("\n", " | "))
        run(HELPER, "keys", "down,return,escape,escape")
    elif name == "delete cut short":
        how = pick.choice(["kill delete", "quit app", "kill app", "pause", "search"])
        deleting = subprocess.Popen([CLI, "delete", "--last", pick.choice(["5m", "60m"]), "--yes"], env=recall.env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        time.sleep(pick.choice([0.02, 0.1, 0.4, 1.5]))
        counts["delete cut short: " + how] += 1
        if how == "kill delete":
            deleting.kill()
        elif how in ("quit app", "kill app"):
            recall.quit(how.split()[0])
        elif how == "pause":
            recall.cli("pause")
        else:
            search(recall)
        try:
            code = deleting.wait(180)
            if code < 0 and how != "kill delete":
                problem("DELETE CRASHED", f"signal {-code} with {how}")
        except subprocess.TimeoutExpired:
            problem("DELETE NEVER ENDED", how)
            deleting.kill()
            deleting.wait()
        if not recall.alive():
            if how not in ("quit app", "kill app"):
                recall.ended(False)
            recall.start()
        resumed(recall)
    elif name == "started twice":
        alone = rate(recall)
        second = subprocess.Popen([APP], env=recall.env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            counts[f"second copy ended with {second.wait(12)}"] += 1
        except subprocess.TimeoutExpired:
            both = rate(recall)
            if not counts["second copy stayed open"]:
                problem("SECOND COPY STAYED OPEN", f"new rows in 12 s, text pictures sound: alone {alone}, both {both}")
            counts["second copy stayed open"] += 1
            say(f"  TWO COPIES alone {alone} both {both}")
            second.send_signal(pick.choice([signal.SIGTERM, signal.SIGKILL]))
            try:
                second.wait(20)
            except subprocess.TimeoutExpired:
                problem("SECOND COPY DID NOT END")
                second.kill()
                second.wait()
    elif name == "capture service":
        run("/usr/bin/pkill", "-9", "-x", "replayd")
    elif name == "command line":
        recall.cli(*pick.choice([("status",), ("search", "budget"), ("retention", "run"), ("index", "status")]), limit=120)
    elif name.startswith("quit"):
        how = name.split(" ", 1)[1]
        if pick.random() < 0.4:
            search(recall)
        recall.quit(how)
        read_reports()
        if pick.random() < 0.5:
            recall.start(wait=pick.uniform(0.1, 3))
            if recall.alive():
                recall.quit(pick.choice(["kill", "term", "quit"]))
            else:
                recall.ended(False)
        recall.start()
        resumed(recall)


ACTIONS = {
    "pause": 6, "sleep": 5, "lock": 4, "screen off": 3, "display": 6, "resolution": 4, "call mode": 3, "search": 7, "settings": 3, "replay": 3,
    "delete while open": 4, "delete cut short": 4, "started twice": 2, "capture service": 2, "command line": 4, "quit quit": 6, "quit menu": 4, "quit term": 1, "quit kill": 2,
}


def stage():
    (work / "note.txt").write_text("Planning notes\n\n")
    site = work / "site"
    site.mkdir()
    for page in range(12):
        (site / f"page{page}.html").write_text(f"<title>Page {page}</title><body style='font:18px system-ui'>" + "".join(f"<h2>Part {n}</h2><p>{'budget garden supplier delivery office travel ' * 12}</p>" for n in range(30)))
    log = work / "site.log"
    spawn("/usr/bin/python3", "-u", "-m", "http.server", "0", "--bind", "127.0.0.1", "--directory", str(site), log=str(log))
    for _ in range(50):
        if " port " in log.read_text():
            break
        time.sleep(0.2)
    base = "http://127.0.0.1:" + log.read_text().split(" port ")[1].split()[0]
    script = work / "busy.command"
    script.write_text("#!/bin/bash\nwhile true; do echo \"step $RANDOM budget garden $(date)\"; sleep 0.4; done\n")
    script.chmod(0o755)
    run("/usr/bin/open", "-a", "Terminal", str(script))
    run("/usr/bin/open", "-a", "Safari", base + "/page0.html")
    run("/usr/bin/open", "-a", "TextEdit", str(work / "note.txt"))
    return base


def session(name, settings, fill, steady, length):
    say(f"SESSION {name} seed {seed} minutes {length:.0f}")
    recall = Recall(name, settings)
    recall.start(wait=10, welcome=True)
    for title in ("Start recording", "Done"):
        for _ in range(25):
            answer = run(WORK, "press", str(recall.process.pid), title)[1]
            if answer.endswith(" 0"):
                break
            time.sleep(2)
        say(" ", answer)
        time.sleep(3)
    recall.opened()
    if fill or steady:
        recall.quit()
        if fill:
            began = time.time()
            code, text = recall.cli("debug", "fill", str(fill), limit=1800)
            say(" ", text[-200:], f"in {time.time() - began:.0f} s")
            if code != 0 or f"FILLED {fill}" not in text:
                problem("FILL FAILED", text[-300:])
                return
            recall.remember_old()
        if steady:
            file = recall.data / "control.json"
            state = json.loads(file.read_text())
            state["visualTrial"] = {"steadySampling": True, "keepUnreadAddressLocally": False}
            part = file.with_suffix(".part")
            part.write_text(json.dumps(state))
            part.chmod(0o600)
            part.replace(file)
        recall.start(wait=10)
    if plan == "microphone":
        microphone_stops(recall, length)
        return
    health(recall, "first")
    if plan == "quits":
        quits_while_writing(recall, length)
        return
    crowd = spawn(HELPER, "crowd", "40")
    end, number = time.time() + length * 60, 0
    names, weights = list(ACTIONS), list(ACTIONS.values())
    first = pick.sample(names, len(names))
    driver = None
    while time.time() < end:
        if driver is None or driver.poll() is not None:
            if run("/usr/bin/pgrep", "-x", "Safari")[0] == 1:
                spawn("/usr/bin/open", "-a", "Safari", stage_base + "/page0.html")
            driver = spawn(WORK, "drive", pick.choice(["write", "web", "switch"]), "60", stage_base, str(work / "print-now"), str(work / "Meeting.app"))
        if crowd.poll() is not None:
            counts["crowd restarted"] += 1
            crowd = spawn(HELPER, "crowd", str(pick.choice([20, 40, 80])))
        name = first.pop() if first else pick.choices(names, weights)[0]
        history.append(f"{name}@{time.time() - started_at:.0f}")
        counts[name] += 1
        number += 1
        act(recall, name)
        if not recall.alive():
            recall.ended(False)
            recall.start()
            resumed(recall)
        read_reports()
        read_hangs()
        if number % 40 == 0:
            for child in (driver, crowd):
                child.send_signal(signal.SIGCONT)
                child.terminate()
                child.wait()
            time.sleep(3)
            if not health(recall, f"after {number}"):
                say("THIS MAC IS REALLY LOCKED, stopping this session")
                break
        if len(problems) > 60:
            say("TOO MANY PROBLEMS, stopping this session")
            break
        time.sleep(pick.choice([0, 0, 0.3, 1, 3]))
    for child in (driver, crowd):
        if child and child.poll() is None:
            child.terminate()
    time.sleep(3)
    health(recall, "last")
    for line in recall.state().get("sources") or []:
        say("   ", line.replace("\n", " ")[:260])
    if plan == "permissions":
        permissions(recall)
    recall.quit()
    recall.start()
    if not recall.alive():
        recall.ended(False)
    recall.check_all()
    say("  REOPENED", recall.state().get("state"), "rows", recall.rows())
    recall.quit()
    if recall.memory:
        say(f"MEMORY first {recall.memory[0]:.0f} highest {max(recall.memory):.0f} last {recall.memory[-1]:.0f} MB, starts {recall.starts}")


def checked(recall, before):
    try:
        written = int.from_bytes((recall.data / "written").read_bytes()[:8], "little")
    except OSError:
        written = 0
    code, text = recall.cli("debug", "crash-check", limit=300)
    counts["checked after a quit"] += 1
    counts["saved by the writer"] += written
    found = re.search(r"SOUND ROWS (\d+)", text)
    if code != 0 or not found:
        damaged = any(word in text for word in ("DAMAGED", "malformed", "not a database", "does not open this database"))
        problem("HISTORY DAMAGED" if damaged else "CHECK FAILED", text[-400:])
        return None
    total = int(found[1])
    if before is not None and total not in (before + written, before + written + 1):
        problem("SAVED ROWS LOST" if total < before + written else "TOO MANY ROWS", f"{before} and {written} written, now {total}")
    return total


def quits_while_writing(recall, length):
    recall.quit()
    recall.env["CRASH_WRITER"] = "1"
    go, end = recall.data / "write-now", time.time() + length * 60
    total = checked(recall, None)
    while time.time() < end and len(problems) < 60:
        go.unlink(missing_ok=True)
        (recall.data / "written").unlink(missing_ok=True)
        recall.start(wait=0)
        recall.opened()
        time.sleep(pick.uniform(0, 3))
        go.touch()
        time.sleep(pick.uniform(0.1, 0.6))
        how = pick.choice(["quit", "quit", "quit", "kill"])
        history.append(f"{how} while writing@{time.time() - started_at:.0f}")
        counts[f"{how} while writing"] += 1
        recall.quit(how)
        read_reports()
        total = checked(recall, total)
        if total is None:
            say("THE HISTORY CANNOT BE CHECKED, stopping this session")
            return
        if recall.held:
            say(f"RECALL IS STILL THERE, stopping this session, history rows {total}")
            return
    go.unlink(missing_ok=True)
    recall.env.pop("CRASH_WRITER")


class MicrophoneLog:
    def __init__(self, recall):
        self.file, self.started, self.ended, self.live, self.silent, self.last = open(recall.log, errors="replace"), 0, 0, 0, 0, 0

    def read(self):
        for line in self.file.read().splitlines():
            if "microphone started" in line:
                self.started += 1
            elif "microphone stop begins" in line:
                self.last = int(line.split("after ")[1].split()[0])
            elif "microphone stop ended" in line:
                self.ended += 1
                if self.last:
                    self.live += 1
                else:
                    self.silent += 1

    def wait(self, name, goal, recall, limit=20):
        end = time.time() + limit
        while time.time() < end and recall.alive():
            self.read()
            if getattr(self, name) >= goal:
                return True
            time.sleep(0.05)
        return False


def tell_late(recall, late, what):
    counts[f"microphone {what} late"] += 1
    if late <= 5:
        problem("MICROPHONE LATE", f"no {what} within 20 s: " + " | ".join(line for line in recall.state().get("sources") or [] if "Audio" in line)[:200])


def microphone_stops(recall, length):
    resumed(recall)
    log, live, silent, late, crashes, rounds = MicrophoneLog(recall), 0, 0, 0, 0, 0
    if not log.wait("started", 1, recall, 60):
        problem("MICROPHONE NOT ON", json.dumps(recall.state().get("sources"))[:500])
        return
    time.sleep(5)
    end = time.time() + length * 60
    while time.time() < end and crashes < 20 and late < 100:
        rounds += 1
        off, on = pick.choice([(("pause",), ("resume",)), (("debug", "simulate", "lock"), ("debug", "simulate", "unlock"))])
        time.sleep(pick.choice([0, 0.1, 0.3, 0.6, 1, 1.5]))
        history.append(f"{off[-1]}@{time.time() - started_at:.0f}")
        log.read()
        ended, started = log.ended, log.started
        recall.cli(*off)
        if not log.wait("ended", ended + 1, recall) and recall.alive():
            late += 1
            tell_late(recall, late, "stop")
        history.append(f"{on[-1]}@{time.time() - started_at:.0f}")
        recall.cli(*on)
        if recall.alive() and not log.wait("started", started + 1, recall):
            late += 1
            tell_late(recall, late, "start")
            resumed(recall)
        if not recall.alive():
            crashes += 1
            log.read()
            for line in recall.log.read_text(errors="replace").splitlines()[-40:]:
                say("     ", line[:200])
            recall.ended(False)
            time.sleep(8)
            read_reports()
            live, silent = live + log.live, silent + log.silent
            say(f"  CRASH {crashes} after {live} stops with sound, {silent} without")
            recall.start(wait=10)
            resumed(recall)
            log = MicrophoneLog(recall)
            log.wait("started", 1, recall, 60)
        if rounds == 5 and not live + log.live:
            problem("NO SOUND PIECES", "the microphone starts, but nothing arrives")
            return
        if rounds % 100 == 0:
            say(f"  STOPS at {time.time() - started_at:.0f} s: {live + log.live} with sound, {silent + log.silent} without, {late} late, crashes {crashes}, memory {recall.footprint():.0f} MB")
            read_reports()
    if late >= 100:
        problem("TOO MANY LATE ANSWERS", "this ended the run early")
    log.read()
    say(f"MICROPHONE STOPS {live + log.live} with sound, {silent + log.silent} without, {late} late, rounds {rounds}, crashes {crashes}")
    recall.quit()
    say(f"  LAST CHECK sound rows {checked(recall, None)}")


def permissions(recall):
    say(run(WORK, "access")[1])
    say("From here the hang watcher may have no access. APP DID NOT ANSWER is the hang check.")
    for service in ("ScreenCapture", "Accessibility"):
        history.append("remove " + service)
        say(f"REMOVED {service}", run("/usr/bin/tccutil", "reset", service))
        for wait in (3, 12, 45):
            time.sleep(wait)
            if not recall.alive():
                recall.ended(False)
                recall.start()
            state = recall.state()
            say(f"  AFTER {wait} s", json.dumps({key: state.get(key) for key in ("state", "message", "accessibilityTrusted", "screenRecording")})[:400])
            for line in state.get("sources") or []:
                say("   ", line.replace("\n", " ")[:200])
        for name in ("pause", "sleep", "started twice", "command line"):
            act(recall, name)
        read_reports()
        read_hangs()
    say(run(WORK, "access")[1])


def main_thread(path):
    lines = path.read_text(errors="replace").split("Call graph:", 1)[-1].splitlines()[1:]
    return lines[: next((n for n, line in enumerate(lines[1:], 1) if " Thread_" in line), len(lines))]


def first_window(name, order):
    folder = work / f"first-{order}-{name}"
    folder.mkdir()
    env = None
    if name == "recall":
        env = Recall(f"first-{order}", None).env
    busy = os.getloadavg()[0]
    began = time.time()
    process = subprocess.Popen([APP if name == "recall" else str(work / "window")], env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    log = folder / "watch.log"
    watcher = spawn(HELPER, "watch", str(process.pid), "0.5", str(folder), log=str(log))
    shown = None
    while time.time() - began < 25:
        time.sleep(0.2)
        if shown is None and run(WORK, "shows", str(process.pid))[1] == "SHOWN":
            shown = time.time() - began
    alive = process.poll() is None
    if alive:
        process.kill()
    process.wait()
    try:
        watcher.wait(10)
    except subprocess.TimeoutExpired:
        watcher.kill()
    after = f"{shown:.1f} s" if shown else "never"
    say(f"FIRST WINDOW {order} {name} load {busy:.1f} window after {after} alive {alive}")
    for line in log.read_text().splitlines():
        say("   ", line)
    for path in sorted(folder.glob("hang-*.txt"))[:1]:
        for line in main_thread(path)[:75]:
            say("   ", line.strip(" +!:|")[:150])


def first_windows():
    for _ in range(12):
        if os.getloadavg()[0] < 3:
            break
        time.sleep(10)
    names = ["recall", "small"] if seed % 2 else ["small", "recall"]
    for order, name in enumerate(names + names, 1):
        try:
            first_window(name, order)
        except Exception as error:
            say("FIRST WINDOW FAILED", order, name, repr(error)[:300])


BIG = {"claudeHiddenBundleIDs": ["test.example.hidden"], "claudeHiddenHosts": ["hidden.example"]}
PLANS = {"smoke": (None, 2000, True), "fresh": (None, 0, False), "big": (BIG, 76000, True), "permissions": (None, 0, False), "quits": (None, 2000, True), "microphone": ({"visualRecord": {"enabled": False}}, 0, False)}
seen |= reports()
settings, fill, steady = PLANS[plan]
try:
    first_windows()
except Exception as error:
    say("FIRST WINDOW FAILED", repr(error)[:300])
stage_base = stage()
say("PLAN", plan, "COMMIT", commit, run(WORK, "access")[1])
try:
    session(plan, settings, fill, steady, minutes)
finally:
    time.sleep(8)
    read_reports(final=True)
    read_hangs(final=True)
    for child in children:
        if child.poll() is None:
            child.terminate()
    display = work / "display.log"
    say("DISPLAY", display.read_text().strip()[-200:] if display.exists() else "never tried")
    say("DID", json.dumps(dict(counts)))
    say("QUITS AFTER A CALL", json.dumps(dict(after_calls)))
    say(f"QUITS {len(quits)} slowest {max(quits, default=0):.1f} s, slowest answer {max(worst, default=0):.2f} s, limit {LIMIT} s")
    say("PROBLEMS", len(problems), json.dumps(dict(collections.Counter(problems))))
