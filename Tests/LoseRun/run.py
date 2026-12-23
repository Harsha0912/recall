import contextlib, fcntl, json, os, pathlib, random, shutil, signal, struct, subprocess, sys, threading, time

work, plan, arm = pathlib.Path(sys.argv[1]), sys.argv[2], sys.argv[3]
if os.environ.get("RECALL_CLOUD_JOB") != "1":
    raise SystemExit("Only for cloud Macs.")
NEW, OLD = work / "app/build/Recall.app", work / "before/Recall.app"
HOUR, CHECK = str(work / "hour"), str(work / "LoseCheck")
MEETING = str(work / "Meeting.app")
pick = random.Random(int(os.environ.get("LOSE_SEED", "11")))
problems = []


def say(*parts):
    print(*parts, flush=True)


def broken(text):
    problems.append(text)
    say("  BROKEN", text)


def run(*command, seconds=60, **options):
    try:
        done = subprocess.run([str(c) for c in command], stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=seconds, **options)
        return done.returncode, (done.stdout + done.stderr).strip()
    except subprocess.TimeoutExpired:
        return 124, "TIMED OUT"


def rest(low, high):
    time.sleep(pick.uniform(low, high))


class Home:
    count = 0

    def __init__(self, name, data=None, like=None):
        Home.count += 1
        self.name = name
        self.data = data or work / f"home{Home.count}-{name}" / "data"
        self.data.mkdir(parents=True, exist_ok=True)
        self.side = work / f"side{Home.count}-{name}"
        self.side.mkdir()
        self.service = like.service if like else f"losetest.{os.getpid()}.{Home.count}"
        self.process = None
        self.began = False if like is None else like.began
        if like is None and arm == "owner":
            self.write("config.json", {"claudeHiddenBundleIDs": ["com.apple.Terminal"], "claudeHiddenHosts": ["example.com"]})

    def write(self, name, value):
        path = self.data / name
        part = path.with_suffix(".part")
        part.write_text(json.dumps(value))
        part.chmod(0o600)
        part.replace(path)

    def env(self, fast=True):
        found = dict(os.environ, RECALL_DATA_DIR=str(self.data), RECALL_MODELS_DIR=str(work / "models"), RECALL_KEYCHAIN_SERVICE=self.service)
        if fast:
            found["RECALL_VIDEO_SEGMENT_SECONDS"] = "10"
        return found

    def start(self, app=NEW, fast=True, wait=45, wants="recording"):
        log = open(self.side / f"app-{int(time.time() * 10)}.log", "w")
        self.process = subprocess.Popen([str(app / "Contents/MacOS/RecallApp")], env=self.env(fast), stdin=subprocess.DEVNULL, stdout=log, stderr=log)
        threading.Thread(target=self.process.wait, daemon=True).start()
        if not self.began:
            time.sleep(8)
            for title in ("Start recording", "Done"):
                say(" ", run(HOUR, "press", self.process.pid, title)[1])
                time.sleep(3)
            say(" ", self.command("call-mode", "on")[:80])
            if arm == "owner":
                state = json.loads((self.data / "control.json").read_text())
                state["visualTrial"] = {"steadySampling": True, "keepUnreadAddressLocally": False}
                self.write("control.json", state)
            self.began = True
        end = time.time() + wait
        while time.time() < end:
            if self.process.poll() is not None:
                return f"ended {self.process.returncode}"
            now = self.status()
            if now.get("pid") == self.process.pid and now.get("state") == wants:
                return wants
            time.sleep(0.5)
        return self.status().get("state", "no status")

    def status(self):
        try:
            return json.loads((self.data / "app-status.json").read_text())
        except (OSError, ValueError):
            return {}

    def told(self):
        now = self.status()
        lines = [line.replace("\n", " ")[:160] for line in now.get("sources") or []]
        return json.dumps({"state": now.get("state"), "message": now.get("message"), "sources": lines})[:900]

    def command(self, *parts, app=NEW):
        return run(app / "Contents/MacOS/recall", *parts, env=self.env(), seconds=60)[1][:900]

    def list(self, files=False):
        out = self.side / f"list-{time.time()}.json"
        run(CHECK, "list", self.data, out, *(["files"] if files else []), env=self.env(), seconds=240)
        try:
            return json.loads(out.read_text())
        except (OSError, ValueError):
            return {"error": "the check gave no answer", "moments": {}, "audio": {}, "video": {}, "transcripts": {}, "unreadable": [], "unlisted": [], "check": "", "pages": ""}

    def kill(self):
        if self.process and self.process.poll() is None:
            self.process.send_signal(signal.SIGKILL)
        while self.process and self.process.poll() is None:
            time.sleep(0.05)

    def quit(self, seconds=40):
        began = time.time()
        self.command("quit")
        while self.process.poll() is None and time.time() - began < seconds:
            time.sleep(0.1)
        slow = self.process.poll() is None
        self.kill()
        return "did not quit" if slow else f"quit in {time.time() - began:.1f} s"


KINDS = ("moments", "audio", "video", "transcripts")


def sizes(found):
    return " ".join(f"{kind} {len(found[kind])}" for kind in KINDS)


def compare(name, before, after, allowed=0, checks_files=True):
    lost, changed = {}, {}
    newest = sorted(before["moments"], key=lambda key: before["moments"][key]["at"])[-2:]
    for kind in KINDS:
        gone = [key for key in before[kind] if key not in after[kind]]
        other = [key for key in before[kind] if key in after[kind] and before[kind][key]["hash"] != after[kind][key]["hash"] and key not in newest]
        if gone:
            lost[kind] = len(gone)
        if other:
            changed[kind] = len(other)
    healthy = after.get("error") is None and after["check"] == "ok;" and after["pages"] == "ok"
    say(f"  RESULT {name}: before [{sizes(before)}] after [{sizes(after)}] lost {lost or 'nothing'} changed {changed or 'nothing'} unreadable {len(after['unreadable'])} unlisted {len(after['unlisted'])} database {'ok' if healthy else [after.get('error'), after['check'][:200], after['pages']]}")
    if sum(lost.values()) > allowed:
        broken(f"{name}: lost {lost}")
    if changed:
        broken(f"{name}: changed {changed}")
    if not healthy:
        broken(f"{name}: database not healthy")
    if checks_files and after["unreadable"]:
        broken(f"{name}: unreadable {after['unreadable'][:2]}")
    return lost


class Busy:
    def __enter__(self):
        note = work / "note.txt"
        note.write_text("Planning notes\n\n")
        run("/usr/bin/open", MEETING)
        run("/usr/bin/open", "-a", "TextEdit", note)
        time.sleep(4)
        self.over = False
        threading.Thread(target=self.type, daemon=True).start()
        return self

    def type(self):
        while not self.over:
            self.hand = subprocess.Popen([HOUR, "drive", "write", "60", "", str(work / "flag"), MEETING], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            self.hand.wait()

    def __exit__(self, *_):
        self.over = True
        self.hand.terminate()
        for name in ("TextEdit", "Meeting"):
            run("/usr/bin/pkill", "-x", name)


def seeded(home):
    state = home.start()
    say("  FIRST START", state)
    if state != "recording":
        say("  STATUS", home.told())
        raise SystemExit("NOT RECORDING")
    first = home.list()
    if first.get("error"):
        say("  CHECK TOOL", first["error"])
        raise SystemExit("THE CHECK TOOL DOES NOT WORK")
    seeds = 76_000 if arm == "owner" else 200
    say(" ", run(CHECK, "seed", home.data, seeds, env=home.env(), seconds=900)[1])
    now = home.list()
    if now.get("error") or len(now["moments"]) < seeds:
        say("  CHECK TOOL", now.get("error"), sizes(now))
        raise SystemExit("THE CHECK TOOL DOES NOT WORK")


def warm(home, seconds=50):
    began = time.time()
    while time.time() - began < seconds * 4:
        time.sleep(5)
        now = home.list()
        if time.time() - began > seconds and now["audio"] and now["video"] and len(now["moments"]) > 201:
            break
    say("  WARM", sizes(now), "after", int(time.time() - began), "s")
    return now


def forced(times=12):
    home = Home("forced")
    seeded(home)
    warm(home)
    for turn in range(times):
        rest(6, 22)
        before = home.list()
        moment = time.time()
        home.kill()
        state = home.start()
        time.sleep(3)
        after = home.list(files=True)
        ends = [row["end"] for row in before["video"].values()]
        compare(f"force quit {turn + 1}", before, after)
        say(f"    came back as {state}, newest saved video ended {moment - max(ends, default=0):.0f} s before the force quit")
        if state != "recording":
            broken(f"force quit {turn + 1}: came back as {state}")
    say(" ", home.quit())
    compare("force quit, all of it", before, home.list(files=True))


def long_video():
    home = Home("long")
    state = home.start(fast=False)
    say("  START", state)
    time.sleep(400)
    before = home.list()
    moment = time.time()
    home.kill()
    home.start(fast=False)
    time.sleep(5)
    after = home.list(files=True)
    compare("force quit with 5-minute videos", before, after)
    for kind in ("moments", "audio", "video"):
        ends = [row["end"] for row in after[kind].values() if row["end"] < moment]
        say(f"    {kind}: newest from before the force quit ended {moment - max(ends, default=0):.0f} s before it")
    home.quit()


def fill(folder):
    filler = folder / "filler"
    rest_file = open(folder / "filler-rest", "wb")
    with open(filler, "wb") as out:
        piece = 1 << 30
        while piece >= 4096:
            try:
                fcntl.fcntl(out.fileno(), 42, struct.pack("=Iiqqq", 4, 3, 0, piece, 0))
            except OSError:
                piece //= 4
    with contextlib.suppress(OSError), rest_file as out:
        piece = 1 << 20
        while piece >= 4096:
            try:
                os.write(out.fileno(), b"\1" * piece)
            except OSError:
                piece //= 4
    return filler


def punch(file):
    piece = 1 << 20
    empty = bytes(piece)
    with open(file, "r+b", buffering=0) as out:
        for start in range(0, file.stat().st_size // piece * piece, piece):
            out.seek(start)
            if out.read(piece) == empty:
                fcntl.fcntl(out.fileno(), 99, struct.pack("=IIqq", 0, 0, start, piece))
        os.fsync(out.fileno())


def image(name, raw=False):
    mount = work / f"mount-{name}"
    mount.mkdir()
    for kind, size in ([("UDIF", "24g"), ("UDIF", "1500m")] if raw else [("SPARSE", "24g")]):
        file = work / f"{name}-{size}{'.dmg' if raw else '.sparseimage'}"
        code, out = run("/usr/bin/hdiutil", "create", "-quiet", "-size", size, "-fs", "APFS", "-layout", "GPTSPUD", "-type", kind, "-volname", name, file, seconds=180)
        if raw and code == 0:
            punch(file)
        used = file.stat().st_blocks * 512 if file.exists() else 0
        say(f"  IMAGE {name}: {size} {kind}, exit {code}, uses {used >> 20} MB")
        if code == 0 and used < 4 << 30:
            attach(file, mount, raw)
            if not os.path.ismount(mount):
                raise SystemExit("THE IMAGE DID NOT OPEN")
            return file, mount
        file.unlink(missing_ok=True)
    raise SystemExit("NO IMAGE")


def attach(file, mount, raw=True):
    mount.mkdir(exist_ok=True)
    kind = ["-imagekey", "diskimage-class=CRawDiskImage"] if raw else []
    return run("/usr/bin/hdiutil", "attach", "-quiet", "-nobrowse", "-owners", "on", *kind, "-mountpoint", mount, file)


def detach(mount):
    run("/usr/bin/hdiutil", "detach", "-quiet", "-force", mount)


def full():
    _, mount = image("full")
    home = Home("full", data=mount / "data")
    seeded(home)
    warm(home)
    filler = fill(mount)
    before = home.list()
    free = shutil.disk_usage(mount).free
    say(f"  FILLED, {free // 1024} KB free")
    for turn in range(6):
        time.sleep(15)
        say(f"  AFTER {15 * (turn + 1)} s", home.told())
    held = home.list(files=True)
    compare("while the disk is full", before, held)
    if home.process.poll() is not None:
        broken("Recall ended on a full disk")
    say("  STATUS COMMAND", home.command("status")[:700].replace("\n", " | "))
    before = held
    home.kill()
    state = home.start(wait=30)
    say("  FORCE QUIT AND OPENED ON THE FULL DISK", state, home.told())
    filler.unlink()
    began = time.time()
    while time.time() - began < 120 and (home.status().get("state") != "recording" or home.process.poll() is not None):
        time.sleep(1)
    say(f"  SPACE BACK, {home.status().get('state')} after {time.time() - began:.0f} s")
    after = warm(home, 30)
    compare("after the space came back", before, home.list(files=True))
    if len(after["moments"]) <= len(before["moments"]):
        broken("nothing new was saved after the space came back")
    if len(after["video"]) <= len(before["video"]):
        broken("no new video after the space came back")
    say(" ", home.quit())
    detach(mount)


def power(times=14):
    file, mount = image("power", raw=True)
    home = Home("power", data=mount / "data")
    seeded(home)
    warm(home)
    copies = []
    for turn in range(times):
        rest(4, 14)
        before = home.list()
        home.process.send_signal(signal.SIGSTOP)
        copy = work / f"cut{turn}.dmg"
        run("/bin/cp", "-c", file, copy)
        home.process.send_signal(signal.SIGCONT)
        copies.append((turn, copy, before, time.time()))
    say(" ", home.quit())
    detach(mount)
    damaged = whole = 0
    for turn, copy, before, moment in copies:
        place = work / f"mount-cut{turn}"
        code, out = attach(copy, place)
        if code:
            broken(f"power cut {turn + 1}: the drive would not open {out[:100]}")
            continue
        cut = Home("cut", data=place / "data", like=home)
        state = cut.start(wait=30)
        time.sleep(2)
        after = cut.list(files=True)
        lost = {kind: [before[kind][key]["end"] for key in before[kind] if key not in after[kind]] for kind in KINDS}
        count = sum(map(len, lost.values()))
        oldest = min((min(ends) for ends in lost.values() if ends), default=moment)
        healthy = after.get("error") is None and after["check"] == "ok;" and after["pages"] == "ok"
        damaged += not healthy
        whole += healthy and count == 0
        say(f"  RESULT power cut {turn + 1}: opened as {state}, database {'ok' if healthy else [after.get('error'), after['check'][:160], after['pages']]}, confirmed {sum(len(before[k]) for k in KINDS)}, lost {count}, oldest lost was {moment - oldest:.0f} s old, unreadable {len(after['unreadable'])}, unlisted {len(after['unlisted'])}")
        if not healthy:
            say("    TOLD", cut.told())
        if after["unreadable"]:
            say("    UNREADABLE", after["unreadable"][:2])
        cut.kill()
        detach(place)
        copy.unlink()
    say(f"  RESULT power cuts: {times}, damaged {damaged}, lost nothing {whole}")
    if damaged:
        broken(f"power cut damaged {damaged} of {times}")


def media_files(data):
    return sorted(str(f.relative_to(data)) for f in data.rglob("*.enc") if f.is_file())


def make_old(data):
    then = time.time() - 86_400
    for file in data.rglob("*"):
        if file.is_file() and ("media" in file.parts or "coverage" in file.parts):
            os.utime(file, (then, then))


def spoil(path, offset, size, value=None):
    with open(path, "r+b") as out:
        out.seek(offset)
        out.write(value * size if value else os.urandom(size))


def damage():
    source = Home("source")
    seeded(source)
    warm(source)
    source.kill()
    make_old(source.data)
    whole = source.list(files=True)
    say("  SOURCE", sizes(whole))
    source.start()
    warm(source, 15)
    source.kill()
    make_old(source.data)
    base = source.data

    def middle(data):
        size = (data / "recall.db").stat().st_size
        spoil(data / "recall.db", size // 2 // 4096 * 4096, 65_536)

    def half(data):
        size = (data / "recall.db").stat().st_size
        os.truncate(data / "recall.db", size // 2 // 4096 * 4096)

    def no_journal(data):
        for end in ("-wal", "-shm"):
            (data / f"recall.db{end}").unlink(missing_ok=True)

    def one_clip(data):
        first = data / next(f for f in media_files(data) if f.startswith("media/"))
        os.truncate(first, first.stat().st_size // 2)

    def journal(data):
        path = data / "recall.db-wal"
        spoil(path, path.stat().st_size // 2, 8_192) if path.exists() else say("  NO JOURNAL")

    cases = {
        "a damaged part in the middle of recall.db": middle,
        "a damaged start of recall.db": lambda data: spoil(data / "recall.db", 0, 4_096, b"\0"),
        "half of recall.db missing": half,
        "a damaged journal": journal,
        "the journal deleted": no_journal,
        "recall.db deleted": lambda data: (no_journal(data), (data / "recall.db").unlink()),
        "recall.db emptied": lambda data: (no_journal(data), os.truncate(data / "recall.db", 0)),
        "recall.db not readable": lambda data: (data / "recall.db").chmod(0),
        "one damaged recording": one_clip,
        "a broken control.json": lambda data: (data / "control.json").write_text("{broken"),
        "a broken config.json": lambda data: (data / "config.json").write_text("{broken"),
        "a read-only data folder": lambda data: data.chmod(0o500),
    }
    for name, change in cases.items():
        home = Home("damage", like=source)
        shutil.rmtree(home.data)
        run("/bin/cp", "-Rcp", base, home.data)
        change(home.data)
        before = media_files(home.data)
        state = home.start(wait=25)
        time.sleep(12)
        after = media_files(home.data)
        gone = [file for file in before if file not in after]
        say(f"  RESULT {name}: {state}, running {home.process.poll() is None}, recordings before {len(before)}, deleted {len(gone)}")
        say("    TOLD", home.told())
        say("    WINDOWS", run(HOUR, "titles", home.process.pid)[1][:500])
        if gone:
            broken(f"{name}: {len(gone)} of {len(before)} recordings deleted")
        if home.process.poll() is not None:
            broken(f"{name}: Recall ended by itself")
        home.kill()
        home.data.chmod(0o700)
        (home.data / "recall.db").exists() and (home.data / "recall.db").chmod(0o600)
        found = home.list(files=True)
        say(f"    THEN [{sizes(found)}] {found.get('error') or found['check'][:120]} pages {found['pages']} unreadable {len(found['unreadable'])}")
        shutil.rmtree(home.data.parent, ignore_errors=True)


def two():
    home = Home("two")
    seeded(home)
    alone = warm(home)
    time.sleep(40)
    single = home.list()
    second = Home("second", data=home.data, like=home)
    began = time.time()
    state = second.start(wait=30)
    say(f"  SECOND COPY {state}, first running {home.process.poll() is None}, second running {second.process.poll() is None}")
    time.sleep(45)
    say("  TOLD", home.told())
    both = home.list(files=True)
    compare("two copies at once", single, both)
    fresh = [row for row in both["video"].values() if row["at"] > began]
    spans = sorted((row["at"], row["end"]) for row in fresh)
    doubled = sum(1 for one, two in zip(spans, spans[1:]) if two[0] < one[1] - 1)
    say(f"  NEW WHILE BOTH RAN: videos {len(fresh)}, overlapping {doubled}, sound {sum(row['at'] > began for row in both['audio'].values())}, text {sum(row['at'] > began for row in both['moments'].values())}")
    if doubled:
        broken("two copies record the same minutes twice")
    before = home.list()
    second.kill()
    time.sleep(10)
    compare("after one copy was force quit", before, home.list(files=True))
    say("  LEFT RUNNING", home.told()[:300])
    say(" ", home.quit())
    del alone


def restore():
    home = Home("restore")
    seeded(home)
    warm(home)
    say(" ", home.quit())
    backup = home.data.parent / "backup"
    run("/bin/cp", "-Rcp", home.data, backup)
    saved = home.list(files=True)
    home.start()
    warm(home, 30)
    home.kill()
    make_old(home.data)
    newer = home.data.parent / "newer"
    run("/bin/cp", "-Rcp", home.data, newer)
    now = Home("newer", data=newer, like=home).list()

    def whole(data):
        shutil.rmtree(data)
        run("/bin/cp", "-Rcp", backup, data)

    def file_only(data):
        shutil.copy2(backup / "recall.db", data / "recall.db")

    def file_and_clean(data):
        file_only(data)
        for end in ("-wal", "-shm"):
            (data / f"recall.db{end}").unlink(missing_ok=True)

    for name, change in {"the whole folder put back": whole, "only recall.db put back, newer journal left": file_only, "only recall.db put back, journal removed": file_and_clean}.items():
        shutil.rmtree(home.data)
        run("/bin/cp", "-Rcp", newer, home.data)
        change(home.data)
        files = media_files(home.data)
        state = home.start(wait=30)
        time.sleep(12)
        gone = len([file for file in files if file not in media_files(home.data)])
        say(f"  RESTORE {name}: {state}, recordings deleted {gone} of {len(files)}")
        say("    TOLD", home.told()[:500])
        compare(name, saved, home.list(files=True))
        home.kill()
    say(f"  NEWER HISTORY HAD [{sizes(now)}]")


def update(times=8):
    home = Home("update")
    home.began = False
    if not OLD.exists():
        return say("  NO OLDER BUILD")
    state = home.start(app=OLD)
    say("  OLDER BUILD", state)
    say(" ", run(CHECK, "seed", home.data, 200, env=home.env(), seconds=300)[1])
    warm(home)
    for turn in range(times):
        rest(5, 16)
        before = home.list()
        if turn % 2:
            home.kill()
            ended = "force quit"
        else:
            ended = home.quit()
        state = home.start(app=NEW if turn % 4 < 2 else OLD)
        time.sleep(3)
        compare(f"update {turn + 1} ({ended}, {'newer' if turn % 4 < 2 else 'older'} build opened as {state})", before, home.list(files=True))
        if state != "recording":
            broken(f"update {turn + 1}: opened as {state}")
    say(" ", home.quit())


def quits(times=10):
    home = Home("quits")
    seeded(home)
    warm(home)
    for turn in range(times):
        rest(5, 16)
        before = home.list()
        moment = time.time()
        ended = home.quit()
        after = home.list(files=True)
        compare(f"quit {turn + 1} ({ended})", before, after)
        ends = [row["end"] for row in after["video"].values()]
        say(f"    newest saved video ended {moment - max(ends, default=0):.0f} s before quitting")
        home.start()


extra = [full] if arm == "owner" else []
PLANS = {
    "smoke": [quits],
    "a": [forced, quits, full],
    "b": [power, restore, two] + extra,
    "c": [damage, update, long_video],
    "d": [power, full],
}

say("PLAN", plan, "ARM", arm, run(HOUR, "access")[1])
for part in PLANS[plan]:
    say(f"PART {part.__name__} at {int(time.time())}")
    began = time.time()
    if part is full and arm == "owner" and plan == "a":
        continue
    try:
        with Busy():
            part() if plan != "smoke" else part(2)
    except (Exception, SystemExit) as error:
        broken(f"{part.__name__} stopped: {type(error).__name__} {error}")
    run("/usr/bin/pkill", "-9", "-f", str(work / "app/build/Recall.app"))
    run("/usr/bin/pkill", "-9", "-f", str(work / "before/Recall.app"))
    say(f"PART DONE {part.__name__} in {time.time() - began:.0f} s")
    if any("CHECK TOOL" in line for line in problems):
        break
say(f"PROBLEMS {len(problems)}")
for line in problems:
    say(" ", line[:300])
