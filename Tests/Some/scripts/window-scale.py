import collections, itertools, os, pathlib, plistlib, re, shutil, statistics, subprocess, sys, time

TURNS = 18
LIVE_TURNS = 2
LIMIT = 45 * 60
NEARLY = 0.05
ENOUGH = 10
MUST = ["long-document-typing", "code"]
SOURCE = os.environ.get("WINDOW_READS_SOURCE", "https://github.com/Harsha0912/recall.git")
BEGAN = time.time()
KINDS = [
    "form", "short-document", "long-document-typing", "long-document-end", "long-document-still",
    "terminal", "fast-terminal", "chat", "web", "changes-mid-read", "secrets", "unusual-characters", "code",
]
LINE = re.compile(
    r"^READS compare (\S+) saved (\S+) asked (\S+) questions (\d+) moments (\d+) outcomes (\S+)"
    r" cpu_ms ([\d.]+) clock_ms ([\d.]+)$", re.M)
LIVE = re.compile(r"^READS live app_ms ([\d.-]+) own_ms ([\d.]+) clock_ms ([\d.]+) characters (-?\d+) apps (.*)$", re.M)
WAYS = {"first": [], "again": [], "slower": ["slower"]}

checks = []


def say(*words):
    print(*words, flush=True)


def check(name, passed):
    checks.append(bool(passed))
    say("PASS" if passed else "FAIL", name)


def left():
    return max(1, LIMIT - (time.time() - BEGAN))


def run(*command, **options):
    return subprocess.run(command, check=True, text=True, capture_output=True, timeout=left(), **options).stdout


def build(commit, room):
    place = room / "main"
    place.mkdir()
    run("git", "archive", "-o", str(room / "main.tar"), commit)
    run("tar", "-xf", str(room / "main.tar"), "-C", str(place))
    log = room / "build.log"
    with open(log, "w") as out:
        done = subprocess.run(
            ["swift", "build", "-c", "release", "-Xswiftc", "-enable-testing", "--product", "WindowReads",
             "--disable-keychain", "--cache-path", str(room / "cache")],
            cwd=place, stdout=out, stderr=subprocess.STDOUT, timeout=left())
    say(f"built {commit} in {time.time() - BEGAN:.0f} s, exit {done.returncode}")
    if done.returncode:
        say("\n".join([x for x in log.read_text().splitlines() if "error:" in x][:15]))
        raise RuntimeError("build")
    return place / ".build/release/WindowReads"


def compare(tool, env):
    cpu = collections.defaultdict(lambda: collections.defaultdict(list))
    marks = collections.defaultdict(set)
    orders = list(itertools.permutations(WAYS))
    for turn in range(TURNS):
        for kind in KINDS:
            for way in orders[turn % len(orders)]:
                found = LINE.findall(run(str(tool), "compare", kind, *WAYS[way], env=env))
                if len(found) != 1 or found[0][0] != kind:
                    raise RuntimeError(f"no answer for {kind}")
                marks[kind].add(found[0][1:6])
                cpu[kind][way].append(float(found[0][6]))
        say(f"turn {turn + 1} of {TURNS} done at {time.time() - BEGAN:.0f} s")
    say(f"{'window':22} {'first':>9} {'again':>8} {'slower':>8}   single turns of again, lowest and highest")
    fit = []
    for kind in KINDS:
        ways = cpu[kind]
        change = {way: [b / a - 1 for a, b in zip(ways["first"], ways[way])] for way in ("again", "slower")}
        same, slow = (statistics.median(change[way]) for way in ("again", "slower"))
        good = abs(same) <= NEARLY and slow > NEARLY
        if good:
            fit.append(kind)
        say(f"{kind:22} {statistics.median(ways['first']):7.3f}ms {same * 100:+7.1f}% {slow * 100:+7.1f}%   "
            f"{min(change['again']) * 100:+.1f}% {max(change['again']) * 100:+.1f}%   {'fine enough' if good else 'TOO COARSE'}")
    for kind in KINDS:
        for way in WAYS:
            say(f"RAW {kind} {way} {' '.join(f'{x:.3f}' for x in cpu[kind][way])}")
    check("every turn is there", all(len(cpu[kind][way]) == TURNS for kind in KINDS for way in WAYS))
    check("same saved text, questions and results every time", all(len(marks[kind]) == 1 for kind in KINDS))
    for kind in MUST:
        check(f"fine enough: {kind}", kind in fit)
    check(f"at least {ENOUGH} of {len(KINDS)} kinds are fine enough, here {len(fit)}", len(fit) >= ENOUGH)


def stage_app(tool, room):
    app = room / "StageApp.app"
    inside = app / "Contents/MacOS"
    inside.mkdir(parents=True)
    shutil.copy2(tool, inside / "StageApp")
    for part in tool.resolve().parent.glob("*.framework"):
        (inside / part.name).symlink_to(part)
    with open(app / "Contents/Info.plist", "wb") as out:
        plistlib.dump({"CFBundleExecutable": "StageApp", "CFBundleIdentifier": "test.example.stage",
                       "CFBundleName": "StageApp", "CFBundlePackageType": "APPL"}, out)
    return app


def running(app):
    done = subprocess.run(["pgrep", "-f", f"^{re.escape(str(app))}/Contents/MacOS/StageApp"],
                          text=True, capture_output=True)
    return [int(x) for x in done.stdout.split()]


def live(tool, env, room):
    app = stage_app(tool, room)
    rows = []
    for turn in range(LIVE_TURNS):
        run("open", "-n", "--env", "WINDOW_READS_CLOUD_MAC=1", str(app), "--args", "stage", str(room / "stage.txt"))
        try:
            time.sleep(3)
            if not running(app):
                return say("live: not measured, the test window's app didn't start or ended at once")
            text = run(str(tool), "live", env=env)
        finally:
            for one in running(app):
                os.kill(one, 9)
        match = LIVE.search(text)
        if not match or match.group(5) != "StageApp" or int(match.group(4)) < 40_000:
            said = re.search(r"^READS live.*$", text, re.M)
            return say("live: not measured,", said.group(0) if said else "no answer")
        rows.append([float(match.group(n)) for n in (1, 2, 3)])
        say(f"live turn {turn + 1}: the app being read {rows[-1][0]:.1f} ms a read, own {rows[-1][1]:.1f} ms,"
            f" clock {rows[-1][2]:.1f} ms")
    say("live: works, the test window was in front at every read")


def main():
    if len(sys.argv) != 2 or not re.fullmatch("[0-9a-f]{40}", sys.argv[1]):
        sys.exit("window-scale.py <commit of main with the measuring tool>")
    if os.environ.get("GITHUB_ACTIONS") != "true" or not os.environ.get("RUNNER_TEMP"):
        sys.exit("Only for a cloud Mac.")
    room = pathlib.Path(os.environ["RUNNER_TEMP"]) / "window-scale"
    room.mkdir()
    try:
        commit = sys.argv[1]
        run("git", "fetch", "-q", "--depth", "1", SOURCE, commit)
        say("macOS", run("sw_vers", "-productVersion").strip(), "cores", run("sysctl", "-n", "hw.ncpu").strip())
        tool = build(commit, room)
        env = dict(os.environ, WINDOW_READS_CLOUD_MAC="1", WINDOW_READS_DIR=str(room))
        compare(tool, env)
        try:
            if left() > 4 * 60:
                live(tool, env, room)
            else:
                say("live: not measured, too little time left")
        except (subprocess.SubprocessError, OSError) as error:
            say("live: not measured,", type(error).__name__)
    except (subprocess.SubprocessError, RuntimeError, OSError) as error:
        say("NOT FINISHED:", type(error).__name__, str(error)[:200], str(getattr(error, "stderr", "") or "")[-600:])
        checks.append(False)
    finally:
        shutil.rmtree(room, ignore_errors=True)
    say(f"CHECKS: {len(checks)} ran, {checks.count(False)} failed")
    sys.exit(1 if False in checks else 0)


main()
