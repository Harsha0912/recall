import collections, json, os, pathlib, plistlib, random, re, signal, subprocess, sys, time

work, commit, parts = pathlib.Path(sys.argv[1]), sys.argv[2], sys.argv[3:] or ["day", "call", "message", "delete"]
app = work / "Recall.app"
CLI, HANDS, BUNDLE = str(app / "Contents/MacOS/recall"), str(work / "hands"), "test.example.recall-walk"
voices, data = work / "voices", work / "data"
env = dict(os.environ, RECALL_CLOUD_JOB="1", RECALL_DATA_DIR=str(data), RECALL_MODELS_DIR=str(work / "models"), RECALL_KEYCHAIN_SERVICE="walktest.recall", RECALL_VIDEO_SEGMENT_SECONDS="30")
hooks = dict(env, RECALL_TEST_HOOKS="1")
NOUNS = "lantern harbor copper orchard bicycle blanket window mountain pencil kitchen tiger garden violin hammer curtain island pepper wagon mirror engine ladder pillow river basket candle dragon feather guitar helmet jacket kettle lemon magnet needle onion parrot rocket saddle tunnel umbrella valley whistle yogurt zebra anchor button castle diamond elbow falcon giraffe hotel insect jungle koala lobster monkey circus walnut planet".split()
SHAPES = ["We put the {} next to the {} before lunch.", "Somebody left a {} and a {} in the office.", "The {} arrived today, but the {} is still missing.", "Please draw a {} beside the {} on the second page.", "The invoice says one {} and one {}."]
BUNDLES = {"teams": "com.microsoft.teams2"}


def say(*parts):
    print(*parts, flush=True)


def out(*args, limit=60, **more):
    try:
        r = subprocess.run(list(map(str, args)), stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=limit, **more)
        return (r.stdout + r.stderr).strip()
    except subprocess.TimeoutExpired:
        return "TIMED OUT"


def make_voices():
    voices.mkdir()
    for n in range(6):
        nouns, pick = NOUNS[n * 10:n * 10 + 10], random.Random(n)
        text = " ".join(pick.choice(SHAPES).format(nouns[i], nouns[i + 1]) for i in range(0, 10, 2))
        out("/usr/bin/say", "-v", ["Samantha", "Daniel", "Karen"][n % 3], "-o", voices / f"v{n}.aiff", text)
    say("VOICES", len(list(voices.glob("*.aiff"))))


def make_app(kind):
    app = work / kind / ("Call.app")
    for folder, name, bundle in ((app / "Contents", "Call", BUNDLES[kind]),):
        (folder / "MacOS").mkdir(parents=True)
        (folder / "MacOS" / name).write_bytes((work / "hands").read_bytes())
        (folder / "MacOS" / name).chmod(0o755)
        (folder / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": bundle, "CFBundleName": name, "CFBundleExecutable": name, "CFBundlePackageType": "APPL", "NSMicrophoneUsageDescription": "A made-up call."}))
    out("/usr/bin/codesign", "-f", "-s", "-", app)
    return app


def join(kind, log):
    return subprocess.Popen([str(work / kind / "Call.app/Contents/MacOS/Call"), "join", kind, str(voices)], env=env, stdin=subprocess.DEVNULL, stdout=open(log, "w"), stderr=subprocess.STDOUT)


def leave(process):
    if process.poll() is None:
        process.terminate()
        try:
            process.wait(25)
        except subprocess.TimeoutExpired:
            process.kill()



STEPS = {
    "day": ["nothing is saved before someone chooses Start recording", "a page is saved and found", "the search window finds a page once it's saved", "nothing is saved during a pause", "nothing is saved after a restart in a pause", "recording goes on after the pause", "nothing is saved while the Mac is locked or asleep", "deleting the last 5 minutes removes them and nothing older", "nothing is lost when Recall is killed"],
    "call": ["meeting notes begin with the call", "the other people's sound is saved until the call ends", "the other people's words are found", "the notes of the call show its words"],
    "message": ["a deletion message left open holds up nothing"],
    "delete": ["menus answer during a big delete", "a big delete removes the day and nothing older", "recording goes on after a big delete"],
}
planned = [name for part in parts for name in STEPS[part]] + ["Recall quits at the end"]
done, began_at = {}, time.time()
process, watcher, starts = None, None, 0


def step(name, good, *detail):
    assert name in planned and name not in done, name
    done[name] = good
    say(f"STEP {'ok' if good else 'NOT TESTED' if good is None else 'FAILED'}: {name}")
    if detail:
        say("   ", *[str(each)[:900] for each in detail])
    if not good:
        picture(re.sub(r"[^a-z]+", "-", name.lower())[:40])


def picture(name):
    (work / "out").mkdir(exist_ok=True)
    out("/usr/sbin/screencapture", "-x", work / "out" / f"{name}.png", limit=20)


def recall(*parts, limit=60):
    return out(CLI, *parts, env=hooks, limit=limit)


def hands(*parts, limit=60):
    return out(HANDS, *parts, env=env, limit=limit)


def iso(moment):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(moment))


def rows(start, end):
    found = re.search(r"moments (\d+), frames (\d+), audio clips (\d+)", recall("debug", "rows", "--from", iso(start), "--to", iso(end)))
    return [int(each) for each in found.groups()] if found else None


def status():
    try:
        return json.loads((data / "app-status.json").read_text())
    except (OSError, ValueError):
        return {}


def control():
    try:
        return json.loads((data / "control.json").read_text())
    except (OSError, ValueError):
        return {}


def audio():
    return next((line.replace("\n", " ") for line in status().get("sources") or [] if line.startswith("Audio")), "no audio line")


def until(limit, test, pause=0.5):
    end = time.time() + limit
    while time.time() < end:
        found = test()
        if found:
            return found
        time.sleep(pause)
    return test()


def start():
    global process, watcher, starts
    starts += 1
    process = subprocess.Popen([str(app / "Contents/MacOS/RecallApp")], env=env, stdin=subprocess.DEVNULL, stdout=open(work / "app.log", "a"), stderr=subprocess.STDOUT)
    watcher = subprocess.Popen([HANDS, "watch", str(process.pid), "3"], env=env, stdin=subprocess.DEVNULL, stdout=open(work / f"watch-{starts}.log", "w"))
    ready = until(60, lambda: status().get("pid") == process.pid and status().get("state") in ("recording", "paused") and status().get("message") != "Setup pending")
    time.sleep(4)
    return bool(ready)


def quit_recall(limit=60):
    if process.poll() is None:
        subprocess.Popen([CLI, "quit"], env=hooks, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        until(limit, lambda: process.poll() is not None)
    if process.poll() is None:
        process.kill()
        process.wait()
        return False
    return True


def slow(since):
    found = []
    for path in work.glob("watch-*.log"):
        for took, at in re.findall(r"SLOW ANSWER ([\d.]+) s at (\d+)", path.read_text()):
            if float(at) + float(took) >= since:
                found.append((float(took), int(at)))
    return sorted(found, reverse=True)


def page(word, seconds=18, more="made-up page about nothing"):
    path = work / "pages" / f"{word}.txt"
    path.parent.mkdir(exist_ok=True)
    path.write_text(f"{word} {more}\n" * 12)
    out("/usr/bin/open", "-F", "-a", "TextEdit", path)
    time.sleep(seconds)


def clear():
    out("/usr/bin/pkill", "-x", "TextEdit")
    time.sleep(1)


def finds(word):
    text = recall("search", "--mode", "keyword", "--kind", "screen", "--json", word)
    try:
        return word in json.dumps(json.loads(text)).lower()
    except ValueError:
        return False


def found_soon(word, limit=25):
    return bool(until(limit, lambda: finds(word), 1))


def chose(*path):
    answer = hands("menu", process.pid, *path)
    say("   ", " | ".join(answer.splitlines()[:3])[:500])
    return re.search(r"CHOSE .* (0|-25204)$", answer, re.M) is not None


def choose(*path):
    clear()
    return chose(*path)


def texts():
    return hands("texts", process.pid)


def press(title):
    return hands("press", process.pid, title).startswith("PRESSED")


def delete_last(title):
    if not choose("Delete Recent", title):
        return False
    if not until(15, lambda: "TEXT Cancel" in texts(), 1):
        return False
    return press("Delete")


def message_open():
    said = texts()
    if not re.search("Deletion result|could not delete|did not finish", said):
        return None
    return next((line[5:] for line in said.splitlines() if re.search("eleted|emoved|Nothing", line)), "a message without words")


def day():
    saved = rows(began_at - 60, time.time() + 5)
    waiting = control().get("paused", True) or not control()
    page("heron")
    before = rows(began_at - 60, time.time() + 5)
    step(STEPS["day"][0], waiting and before == [0, 0, 0], "control", control(), "rows", before)
    clear()
    welcome()
    for word in ("maple", "cobalt"):
        page(word)
    step(STEPS["day"][1], found_soon("maple") and found_soon("cobalt"), "status", status().get("state"), audio())
    window_search()
    pause_steps()
    away_steps()
    small_delete()
    page("juniper")
    known = [word for word in ("maple", "cobalt", "birch", "juniper") if found_soon(word)]
    process.kill()
    process.wait()
    opened = start()
    page("sorrel")
    kept = [word for word in known if found_soon(word)]
    step(STEPS["day"][8], opened and len(known) >= 3 and kept == known and found_soon("sorrel"), "before", known, "after", kept, "new page", finds("sorrel"))


def welcome():
    seen = until(20, lambda: press("Start recording"), 1)
    time.sleep(4)
    ended = press("Done")
    recording = until(40, lambda: status().get("state") == "recording")
    say("    welcome: start", seen, "done", ended, "state", status().get("state"), status().get("message"))
    if not recording:
        picture("welcome")
        raise RuntimeError("Recall never started recording")


def window_search():
    page("walnut")
    saved = found_soon("walnut", 40)
    clear()
    opened = chose("Search Recall")
    time.sleep(2)
    hands("write", "walnut")
    shown = until(20, lambda: "walnut made-up" in texts(), 1)
    picture("search")
    step(STEPS["day"][2], bool(opened and saved and shown), "opened", opened, "saved", saved, "shown", bool(shown))
    hands("close", process.pid)
    clear()


def pause_steps():
    paused = choose("Pause Recording") and until(10, lambda: control().get("paused"))
    time.sleep(4)
    since = time.time()
    page("zinnia")
    clear()
    got = rows(since, time.time() + 1)
    step(STEPS["day"][3], bool(paused) and got == [0, 0, 0] and not finds("zinnia"), "paused", bool(paused), "rows", got)
    ended = quit_recall()
    opened = start()
    page("yucca")
    clear()
    got = rows(since, time.time() + 1)
    step(STEPS["day"][4], ended and opened and bool(control().get("paused")) and got == [0, 0, 0] and not finds("yucca"), "quit", ended, "opened", opened, "rows", got)
    resumed = choose("Resume Recording") and until(10, lambda: not control().get("paused"))
    time.sleep(3)
    page("birch")
    step(STEPS["day"][5], bool(resumed) and found_soon("birch") and not finds("zinnia") and not finds("yucca"), "resumed", bool(resumed))


def away_steps():
    good, told = True, []
    quit_recall()
    env["RECALL_TEST_HOOKS"] = "1"
    start()
    for away, back, word in (("lock", "unlock", "quince"), ("sleep", "wake", "fennel")):
        answer = recall("debug", "simulate", away)
        time.sleep(4)
        since = time.time()
        page(word)
        clear()
        got = rows(since, time.time() + 1)
        recall("debug", "simulate", back)
        time.sleep(3)
        good = good and "handled" in answer and got == [0, 0, 0] and not finds(word)
        told.append((away, answer.splitlines()[:1], got))
    page("sesame")
    after = found_soon("sesame")
    quit_recall()
    del env["RECALL_TEST_HOOKS"]
    start()
    step(STEPS["day"][6], good and after, "pretended with Recall's own test switch", told, "recording afterwards", after)


def small_delete():
    old = [word for word in ("maple", "cobalt") if finds(word)]
    while time.time() < began_at + 420:
        time.sleep(5)
    since = time.time()
    page("quartz")
    page("willow")
    before = found_soon("quartz") and found_soon("willow")
    asked = delete_last("Last 5 Minutes")
    said = until(90, message_open, 2)
    press("OK")
    left = [word for word in ("quartz", "willow") if finds(word)]
    kept = [word for word in old if finds(word)]
    step(STEPS["day"][7], before and asked and bool(said) and not left and len(old) == 2 and kept == old, "asked", asked, "said", said, "still found", left, "older", old, "kept", kept)


def spoken(start, end):
    text = recall("debug", "sound", str(start), str(end))
    clips = [(float(a), float(b)) for a, b in re.findall(r"CLIP system ([\d.]+) ([\d.]+)", text)]
    words = [(float(a), b) for a, b in re.findall(r"WORDS system ([\d.]+) (.*)", text)]
    return clips, words, text


def warm_up():
    began = time.time()
    first = out(CLI, "transcribe", voices / "v0.aiff", env=env, limit=600)
    works = sum(noun in first.lower() for noun in NOUNS[:10]) >= 5
    say("    speech model works", works, "after", round(time.time() - began), "s", "" if works else first[-300:])
    began = time.time()
    out("/usr/bin/afplay", voices / "v0.aiff")
    out("/usr/bin/afplay", voices / "v1.aiff")
    time.sleep(40)
    heard = "WORDS mic" in recall("debug", "sound", str(began), str(time.time() + 1)) or until(80, lambda: "WORDS mic" in recall("debug", "sound", str(began), str(time.time() + 1)), 5)
    say("    the app wrote down microphone sound before the call", bool(heard))
    return works


def sound_log(start):
    minutes = int((time.time() - start) / 60) + 2
    logged = out("/usr/bin/log", "show", "--last", f"{minutes}m", "--style", "compact", "--predicate", f'processID == {process.pid} AND subsystem == "io.github.harsha0912.recall"', limit=180)
    for line in logged.splitlines():
        found = re.search(r"call sound .*|call app: .*|meeting .*ended.*", line)
        if found:
            say("    LOG", line[:23], found[0][:200])


def call():
    make_voices()
    make_app("teams")
    clear()
    log = work / "call.log"
    works = warm_up()
    talk, first = join("teams", log), time.time()
    began = until(45, lambda: "system recording" in audio())
    say("    call:", log.read_text().splitlines()[:1], "after", round(time.time() - first, 1), "s", audio())
    menu = hands("menu", process.pid)
    begun = bool(began) or "Stop Meeting Notes" in menu or "Review Last Meeting" in menu
    step(STEPS["call"][0], begun, "status", audio(), "menu", [line for line in menu.splitlines() if re.search("eeting|Teams|otes", line)][:5])
    first, on, looks = time.time(), 0, 0
    while time.time() < first + 120:
        on, looks = on + ("system recording" in audio()), looks + 1
        time.sleep(1)
    last, alive = time.time(), talk.poll() is None
    leave(talk)
    said = [(int(a), int(n), int(length)) for a, n, length in re.findall(r"SAY (\d+) v(\d) true (\d+)", log.read_text())]
    whole = [(at, n, length) for at, n, length in said if at >= first + 2 and at + length < last - 1]
    if not began or not whole or not alive:
        whole = whole or [(int(first), 0, 1)]
    total, covered, clips = sum(length for _, _, length in whole), 0, []

    def saved():
        nonlocal clips, covered
        clips = spoken(first - 10, last + 20)[0]
        covered = sum(any(a - 1 <= at + second <= b + 1 for a, b in clips) for at, n, length in whole for second in range(length))
        return covered >= 0.9 * total

    time.sleep(20)
    until(90, saved, 10)
    say("    call app ran to the end", alive, "| sound on in", on, "of", looks, "looks | pieces", len(whole))
    sound_log(first)
    step(STEPS["call"][1], alive and covered >= 0.9 * total, "saved seconds of speech", covered, "of", total, "clips", len(clips), "last ends", round(max([b for _, b in clips], default=0) - last, 1), "s after hanging up")
    kept = []

    def score():
        nonlocal kept
        words = spoken(first - 10, last + 20)[1]
        kept = [sum(noun in " ".join(said for start, said in words if at - 25 <= start <= at + length + 5).lower() for noun in NOUNS[n * 10:n * 10 + 10]) for at, n, length in whole]
        return sum(kept) >= 0.7 * 10 * len(kept)

    enough = until(420 if covered >= 0.9 * total else 60, score, 10)
    step(STEPS["call"][2], True if enough else False if works else None, "key words", sum(kept), "of", 10 * len(kept), "by piece", kept)
    opened = chose("Review Last Meeting")
    time.sleep(4)
    shown = texts().lower()
    nouns = [noun for noun in NOUNS if noun in shown]
    step(STEPS["call"][3], opened and len(nouns) >= 3, "opened", opened, "words of the call on the page", len(nouns), nouns[:12])
    picture("notes")
    hands("close", process.pid)


def message():
    page("poppy")
    ready = found_soon("poppy")
    asked = delete_last("Last 5 Minutes")
    said = until(90, message_open, 2)
    if not said:
        step(STEPS["message"][0], None if not asked else False, "asked", asked, "no message came")
        return
    since = time.time()
    page("lotus")
    new = found_soon("lotus", 40)
    recall("pause", limit=25)
    paused = until(15, lambda: status().get("state") == "paused")
    recall("resume", limit=25)
    resumed = until(15, lambda: status().get("state") == "recording")
    still = message_open()
    step(STEPS["message"][0], bool(new and paused and resumed and still), "page saved", new, "Recall says paused", bool(paused), "and recording again", bool(resumed), "message still open", bool(still))
    press("OK")
    clear()


def delete():
    quit_recall()
    now = time.time()
    old, recent = (now - 40 * 86400, now - 2 * 86400), (now - 80000, now - 900)
    began = time.time()
    filled = [recall("debug", "fill", str(count), *map(str, span), limit=1200) for count, span in ((20000, old), (20000, recent))]
    say("   ", filled, "in", round(time.time() - began), "s")
    before, day_before = rows(*old), rows(*recent)
    if filled != ["FILLED 20000"] * 2 or not before or not day_before or before[0] < 19990 or day_before[0] < 19990:
        raise RuntimeError(f"the made-up history isn't complete: {before} {day_before}")
    size = sum(path.stat().st_size for path in data.glob("recall.db*")) / 1e6
    start()
    say("    history", f"{size:.0f} MB, older", before, "last day", day_before)
    moving = subprocess.Popen([HANDS, "moving"], env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL)
    time.sleep(25)
    asked, since = delete_last("Last 24 Hours"), time.time()
    looks, said, open_menu = [], None, True
    while time.time() < since + 1200 and not said:
        time.sleep(15)
        said = message_open()
        if process.poll() is not None:
            break
        if open_menu and not said:
            answer = hands("menu", process.pid, limit=40).splitlines()
            looks.append((round(time.time() - since), answer[0] if answer else "nothing"))
            open_menu = bool(answer) and re.match(r"MENU [1-9]", answer[0]) is not None
    took = time.time() - since
    waits = slow(since)
    longest = waits[0][0] if waits else 0
    say("    delete took about", round(took), "s, longest wait for an answer", longest, "s, waits", waits[:6])
    say("    menu looks", looks[:40])
    held = took >= 60
    step(STEPS["delete"][0], None if not asked or not held and longest < 10 else longest < 10 and bool(said), "asked", asked, "longest", longest, "s of about", round(took), "s")
    hands("cancel", process.pid)
    press("OK")
    time.sleep(5)
    after, day_after = rows(*old), rows(*recent)
    step(STEPS["delete"][1], bool(said) and before == after and bool(before and before[0]) and day_after == [0, 0, 0], "older", before, "then", after, "last day", day_before, "then", day_after, "said", said)
    pictures = [(rows(at, at + 10) or [0, 0, 0])[1] for at in range(int(since) + 10, int(since + took) - 10, 10)]
    worst = run = 0
    for count in pictures:
        run = 0 if count else run + 1
        worst = max(worst, run)
    say("    MEASURED ONLY pictures in each 10 s of the delete", pictures, "longest gap about", worst * 10, "s")
    moving.kill()
    page("saffron")
    step(STEPS["delete"][2], found_soon("saffron", 60), "state", status().get("state"))


def crashes():
    folder = pathlib.Path.home() / "Library/Logs/DiagnosticReports"
    names = []
    for path in folder.glob("*"):
        if path.name.lower().startswith("recall") and path.stat().st_mtime > began_at:
            names.append(path.name)
            (work / "out").mkdir(exist_ok=True)
            (work / "out" / path.name).write_bytes(path.read_bytes())
    return names


def prepare():
    data.mkdir(mode=0o700)
    build = out("/usr/sbin/sysctl", "-n", "kern.osversion")
    for name, content in (("lock-check.json", {"build": build, "learnedAt": "2026-12-22T00:00:00Z"}), ("config.json", {"recordPrivateWindows": True})):
        (data / name).write_text(json.dumps(content))
        (data / name).chmod(0o600)
    out("/usr/bin/defaults", "write", BUNDLE, "meetingNotesPreference.teams", "always")
    out("/usr/bin/defaults", "write", "com.apple.TextEdit", "NSQuitAlwaysKeepsWindows", "-bool", "false")
    say(hands("access"))
    start()
    say("    first start:", status().get("state"), status().get("message"), "|", audio())


def main():
    say("STEPS PLANNED", len(planned))
    prepare()
    if "day" not in parts:
        try:
            welcome()
        except RuntimeError as error:
            say("    STOPPED AT THE START", error)
            parts.clear()
    for part in list(parts):
        began = time.time()
        try:
            {"day": day, "call": call, "message": message, "delete": delete}[part]()
        except Exception as error:
            say("    STOPPED IN", part, repr(error)[:600])
        for name in STEPS[part]:
            if name not in done:
                step(name, False, "the walk didn't get this far")
        say("    PART", part, "took", round(time.time() - began), "s")
    for name in planned[:-1]:
        if name not in done:
            step(name, False, "the walk didn't get this far")
    began = time.time()
    ended = quit_recall()
    step(planned[-1], ended, round(time.time() - began, 1), "s")
    names = crashes()
    if names:
        say("CRASH REPORTS:", ", ".join(names))
    failed, open_steps = [name for name in planned if done.get(name) is False], [name for name in planned if done.get(name) is None]
    say("RESULT", commit[:9], "ok", len(planned) - len(failed) - len(open_steps), "failed", len(failed), "not tested", len(open_steps))
    say(f"STEPS FINISHED 0 AT {int(time.time())}")
    sys.exit(1 if failed or open_steps or names else 0)


main()
