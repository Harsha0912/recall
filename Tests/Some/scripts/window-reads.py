import collections, os, pathlib, re, shutil, statistics, subprocess, sys, time

ROUNDS = 5
LIVE_ROUNDS = 3
LIMIT = 45 * 60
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

checks = []
helpers = []


def say(*words):
    print(*words, flush=True)


def check(name, passed):
    checks.append(bool(passed))
    say("PASS" if passed else "FAIL", name)


def left():
    return max(1, LIMIT - (time.time() - BEGAN))


def run(*command, **options):
    return subprocess.run(command, check=True, text=True, capture_output=True, timeout=left(), **options).stdout


def build(name, commit, room):
    place = room / name
    place.mkdir()
    archive = room / f"{name}.tar"
    run("git", "archive", "-o", str(archive), commit)
    run("tar", "-xf", str(archive), "-C", str(place))
    began = time.time()
    log = room / f"{name}.log"
    with open(log, "w") as out:
        done = subprocess.run(
            ["swift", "build", "-c", "release", "-Xswiftc", "-enable-testing", "--product", "WindowReads",
             "--disable-keychain", "--cache-path", str(room / "cache")],
            cwd=place, stdout=out, stderr=subprocess.STDOUT, timeout=left())
    say(f"built {name} {commit} in {time.time() - began:.0f} s, exit {done.returncode}")
    if done.returncode:
        say("\n".join([x for x in log.read_text().splitlines() if "error:" in x][:15]))
        raise RuntimeError("build")
    return place / ".build/release/WindowReads"


def compare(tools, env):
    marks = collections.defaultdict(lambda: collections.defaultdict(set))
    cpu = collections.defaultdict(lambda: collections.defaultdict(list))
    clock = collections.defaultdict(lambda: collections.defaultdict(list))
    orders = [["before", "after", "again"], ["after", "again", "before"], ["again", "before", "after"]]
    for number in range(ROUNDS):
        for who in orders[number % 3]:
            text = run(str(tools["after" if who == "after" else "before"]), "compare", env=env)
            for kind, saved, asked, questions, moments, outcomes, own, wall in LINE.findall(text):
                marks[kind][(saved, asked, questions, moments, outcomes)].add(who)
                cpu[kind][who].append(float(own))
                clock[kind][who].append(float(wall))
        typed = {who: cpu["long-document-typing"][who][-1:] for who in ("before", "after", "again")}
        say(f"round {number + 1} of {ROUNDS} done at {time.time() - BEGAN:.0f} s, typing {typed}")
    say(f"{'window':22} {'before':>9} {'after':>9} {'change':>8} {'again':>8}   clock before -> after, questions")
    middle = {}
    for kind in KINDS:
        by = {who: statistics.median(cpu[kind][who]) for who in ("before", "after", "again") if cpu[kind][who]}
        if len(by) < 3:
            continue
        middle[kind] = by
        wall = [statistics.median(clock[kind][who]) for who in ("before", "after")]
        asked = sorted({mark[2] for mark in marks[kind]})
        say(f"{kind:22} {by['before']:7.3f}ms {by['after']:7.3f}ms {(by['after'] / by['before'] - 1) * 100:+7.1f}%"
            f" {(by['again'] / by['before'] - 1) * 100:+7.1f}%   {wall[0]:.3f} -> {wall[1]:.3f} ms, {'/'.join(asked)}")
    for kind in KINDS:
        full = all(len(cpu[kind][who]) == ROUNDS for who in ("before", "after", "again"))
        check(f"same saved text, order of questions and results: {kind}", full and len(marks[kind]) == 1)
    for kind in KINDS:
        by = middle.get(kind)
        check(f"not slower by more than 5% or 0.1 ms: {kind}",
              by and by["after"] - by["before"] <= max(0.05 * by["before"], 0.1))
    typing = middle.get("long-document-typing")
    turns = cpu["long-document-typing"]
    gain = typing["before"] - typing["after"] if typing else 0
    check("typing in a long document takes at least 25% less", typing and gain >= 0.25 * typing["before"])
    check("its slowest turn after beats the fastest before", typing and max(turns["after"]) < min(turns["before"]))
    check("the same version twice differs by less than a fifth of the gain",
          typing and abs(typing["again"] - typing["before"]) < gain / 5)


def live(tools, env, room):
    found = collections.defaultdict(list)
    app = room / "StageApp"
    shutil.copy2(tools["before"], app)
    for number in range(LIVE_ROUNDS):
        for who in (["before", "after"] if number % 2 == 0 else ["after", "before"]):
            stage = subprocess.Popen([str(app), "stage", str(room / "stage.txt")], env=env,
                                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            helpers.append(stage)
            try:
                time.sleep(3)
                text = run(str(tools[who]), "live", env=env)
            finally:
                stage.kill()
                stage.wait()
            match = LIVE.search(text)
            if not match or match.group(5) != "StageApp" or int(match.group(4)) < 40_000:
                return say("live: not measured here,", (match.group(0) if match else "no permission or no window"))
            found[who].append([float(match.group(n)) for n in (1, 2, 3)])
    for who in ("before", "after"):
        rows = list(zip(*found[who]))
        say(f"live {who}: the app being read {statistics.median(rows[0]):.1f} ms a read"
            f" (turns {', '.join(f'{x:.1f}' for x in rows[0])}), own {statistics.median(rows[1]):.1f} ms,"
            f" clock {statistics.median(rows[2]):.1f} ms")


def main():
    if len(sys.argv) != 3 or not all(re.fullmatch("[0-9a-f]{40}", word) for word in sys.argv[1:]):
        sys.exit("window-reads.py <commit before> <commit after>")
    if os.environ.get("GITHUB_ACTIONS") != "true" or not os.environ.get("RUNNER_TEMP"):
        sys.exit("Only for a cloud Mac.")
    room = pathlib.Path(os.environ["RUNNER_TEMP"]) / "window-reads"
    room.mkdir()
    try:
        before, after = sys.argv[1:3]
        run("git", "fetch", "-q", "--depth", "2", SOURCE, after)
        if run("git", "rev-parse", f"{after}~1").strip() != before:
            raise RuntimeError("the second commit doesn't sit on the first")
        say("before", before, "after", after)
        say("macOS", run("sw_vers", "-productVersion").strip(), "cores", run("sysctl", "-n", "hw.ncpu").strip())
        say(run("git", "diff", "--stat", before, after))
        tools = {name: build(name, commit, room) for name, commit in (("before", before), ("after", after))}
        env = dict(os.environ, WINDOW_READS_CLOUD_MAC="1", WINDOW_READS_DIR=str(room))
        compare(tools, env)
        try:
            if left() > 6 * 60:
                live(tools, env, room)
            else:
                say("live: not measured here, too little time left")
        except (subprocess.SubprocessError, OSError) as error:
            say("live: not measured here,", type(error).__name__)
    except (subprocess.SubprocessError, RuntimeError, OSError) as error:
        say("stopped:", type(error).__name__, str(getattr(error, "stderr", "") or "")[-600:])
        checks.append(False)
    finally:
        for helper in helpers:
            if helper.poll() is None:
                helper.kill()
        shutil.rmtree(room, ignore_errors=True)
    say(f"CHECKS: {len(checks)} ran, {checks.count(False)} failed")
    sys.exit(1 if False in checks else 0)


main()
