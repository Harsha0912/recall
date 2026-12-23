import json, os, pathlib, random, subprocess, sys, threading, time

work = pathlib.Path(sys.argv[1])
APP, EYES, TOOL = work / "Recall.app", work / "eyes", work / "tool"
SLOW_MS, FIRST_MS = 2000, 5000
problems, untested = [], []

CASES = [
    ("one plain word", "invoice", ["Invoice 2291"], 1),
    ("the beginning of a word", "invoi", ["Invoice 2291"], 3),
    ("capital letters", "INVOICE", ["Invoice 2291"], 1),
    ("a first name", "Ottilie", ["garden-team", "shed roof"], 2),
    ("a full name", "ottilie brandt", ["garden-team", "shed roof"], 2),
    ("two words", "harbor print", ["Harbor Print"], 3),
    ("a word only said out loud", "plumber", ["plumber"], 1),
    ("an app's error", "widgetCount", ["widgetCount"], 1),
    ("a price", "$48.50", ["Invoice 2291"], 3),
    ("an email address", "ops@harborprint.example", ["Invoice 2291"], 3),
    ("a file name", "budget_final.xlsx", ["budget_final"], 3),
    ("a tag", "#garden", ["garden-team"], 5),
    ("a name with an accent, typed without", "cafe lumen", ["Café Lumen"], 1),
    ("a name with an accent", "Café Lumen", ["Café Lumen"], 1),
    ("a straight apostrophe for a curly one", "don't forget", ["Packing list"], 3),
    ("a word before a bullet", "rope", ["Packing list"], 3),
    ("Russian", "счёт", ["Счёт за печать"], 1),
    ("Korean, the start of a word", "회의", ["민지"], 1),
    ("a word from yesterday", "lighthouse", ["Reading list"], 1),
]
NOTED = [
    ("a typo", "invocie"),
    ("a typo in a name", "Otillie"),
    ("a question", "what paint did we choose for the kitchen"),
    ("a time", "3 pm"),
    ("a day", "yesterday"),
    ("a date", "December 30"),
    ("only an emoji", "🎉"),
    ("Japanese inside a sentence", "東京"),
    ("one letter", "a"),
    ("words in quotes", '"harbor print"'),
    ("nothing like it", "zzqxv"),
    ("only spaces", "   "),
]


def say(*parts):
    print(*parts, flush=True)


def run(*command, limit=60, env=None, data=None):
    try:
        done = subprocess.run([str(c) for c in command], input=data, stdin=None if data else subprocess.DEVNULL, capture_output=True, text=True, timeout=limit, env=env)
        return (done.stdout + done.stderr).strip()
    except subprocess.TimeoutExpired:
        return f"TIMED OUT after {limit}s"


def verdict(name, good, note="", tested=True):
    say("CASE", ("works" if good else "BROKEN") if tested else "NOT TESTED", "|", name, "|", note)
    if not tested:
        untested.append(name)
    elif not good:
        problems.append(name)


class Recall:
    def __init__(self):
        self.data = work / "history"
        self.data.mkdir(mode=0o700)
        self.env = dict(os.environ, RECALL_DATA_DIR=str(self.data), RECALL_MODELS_DIR=str(work / "models"), RECALL_KEYCHAIN_SERVICE=f"stranger.{os.getpid()}")
        self.process = None

    def keys(self):
        out = run(APP / "Contents/MacOS/RecallApp", env=dict(self.env, STRANGER_KEYS="1", DYLD_INSERT_LIBRARIES=str(work / "key.dylib")))
        say(" ", out)
        if "KEYS 0 0" not in out:
            raise SystemExit("NO KEYS")

    def open(self, wait=8):
        self.process = subprocess.Popen([str(APP / "Contents/MacOS/RecallApp")], env=self.env, stdin=subprocess.DEVNULL, stdout=open(work / "app.log", "a"), stderr=subprocess.STDOUT)
        threading.Thread(target=self.process.wait, daemon=True).start()
        time.sleep(wait)

    def alive(self):
        return self.process.poll() is None

    def quit(self):
        run(APP / "Contents/MacOS/recall", "quit", limit=30, env=self.env)
        try:
            self.process.wait(30)
        except subprocess.TimeoutExpired:
            self.process.kill()
            return False
        return True

    def eyes(self, *parts, limit=90):
        out = run(EYES, parts[0], self.process.pid, *parts[1:], limit=limit)
        line = next((l for l in out.splitlines() if l.startswith("JSON ")), None)
        return json.loads(line[5:]) if line else {"error": out[-300:] or "no answer"}


def brief(found):
    if "error" in found:
        return found["error"]
    top = " // ".join(row[:70] for row in found.get("rows", [])[:3])
    other = "" if found.get("rows") else " said: " + " / ".join(found.get("said", [])[:4])
    return f"{found.get('first_ms', '-')} to {found.get('done_ms', '-')} ms, {found.get('count', 0)} rows: {top}{other}"[:380]


def place(found, wanted):
    for index, row in enumerate(found.get("rows", [])):
        if any(word.lower() in row.lower() for word in wanted):
            return index + 1
    return None


def screen(name):
    run("/usr/sbin/screencapture", "-x", work / f"{name}.png", limit=15)


def search(recall, name, words, wanted, top, slow=SLOW_MS):
    found = recall.eyes("type", words, "15")
    at = place(found, wanted)
    late = found.get("done_ms", 10**6) > slow or found.get("timed_out")
    verdict(f"{name}: {words}", at is not None and at <= top and not late, f"place {at}, allowed {top}{', TOO SLOW' if late else ''}; {found.get('way')}; {brief(found)}", tested=found.get("same") is True)
    if not recall.alive():
        verdict(f"{name}: the app keeps running", False)
        recall.open()
    return found


def main():
    began = time.time()
    recall = Recall()
    recall.keys()
    recall.open()
    for title in ("Start recording", "Done"):
        say("  first start,", title, recall.eyes("press", title).get("pressed"))
        time.sleep(2)
    say("STEP empty history")
    opened = recall.eyes("open")
    say("  ", opened)
    verdict("search opens from the menu", opened.get("open") is True, f"{opened.get('ms')} ms")
    say("SAY empty history |", brief(recall.eyes("look")))
    found = recall.eyes("type", "invoice", "15")
    say("  ", found.get("way"), found.get("how"))
    verdict("typing works right after opening from the menu", opened.get("keyboard") is True and found.get("way") == "keys", f"keyboard in search: {opened.get('keyboard')}, in front: {opened.get('front')}, {found.get('way')}", tested=opened.get("how") == "menu click")
    verdict("empty history: finds no made-up invoice and doesn't hang", place(found, ["Invoice 2291"]) is None and not found.get("timed_out"), brief(found), tested=found.get("same") is True)
    screen("empty")
    recall.eyes("key", "53")
    verdict("the app quits", recall.quit())

    say("STEP a few hours of history")
    say(" ", run(TOOL, "fill", recall.data, limit=120))
    recall.open(6)
    opened = recall.eyes("open")
    say("  ", opened)
    search(recall, "first search after opening", "invoice", ["Invoice 2291"], 1, FIRST_MS)
    time.sleep(60)
    for name, words, wanted, top in CASES:
        search(recall, name, words, wanted, top)

    say("STEP noted only, unless it crashes or hangs")
    for name, words in NOTED:
        found = recall.eyes("type", words, "15")
        say("SAY", name, "|", words, "|", "typed" if found.get("same") else "NOT TYPED", "|", brief(found))
        if not recall.alive() or found.get("timed_out") or found.get("done_ms", 10**6) > SLOW_MS:
            verdict(f"{name}: answers and keeps running", False, brief(found))
            if not recall.alive():
                recall.open()

    say("STEP long pasted text")
    letters = random.Random(5)
    words = ["".join(letters.choice("abcdefghijklmnoprstuvwz") for _ in range(letters.randint(3, 11))) for _ in range(8000)]
    for name, text in (("8,000 different words", " ".join(words)), ("one word 5,000 times", "invoice " * 5000)):
        run("/usr/bin/pbcopy", data=text)
        found = recall.eyes("paste", "60", limit=120)
        verdict(f"pasting {name}", recall.alive() and not found.get("timed_out") and "error" not in found and found.get("done_ms", 10**6) <= SLOW_MS, f"{found.get('typed')} letters; {brief(found)}", tested=(found.get("typed") or 0) > 10000)
        if not recall.alive():
            recall.open()
    search(recall, "a plain word after pasting", "invoice", ["Invoice 2291"], 1)

    say("STEP filter by day")
    ready = place(search(recall, "before the filter", "lighthouse", ["Reading list"], 1), ["Reading list"]) is not None
    found = recall.eyes("period", "Today")
    say("SAY only today |", found.get("label"), "|", brief(found))
    verdict("only today leaves out what's from yesterday", "error" not in found and place(found, ["Reading list"]) is None, brief(found), tested=ready)
    found = recall.eyes("period", "Any time")
    verdict("any time brings it back", place(found, ["Reading list"]) is not None, brief(found), tested=ready)

    say("STEP open a result")
    ready = place(search(recall, "before opening", "invoice", ["Invoice 2291"], 1), ["Invoice 2291"]) == 1
    found = recall.eyes("key", "36")
    screen("opened")
    seen = " ".join(found.get("said", []) + found.get("rows", []))
    verdict("Return opens the result", recall.alive() and "2291" in seen, " / ".join(found.get("said", []))[:300], tested=ready)
    found = recall.eyes("key", "53")
    verdict("Escape goes back or closes", recall.alive(), brief(found))

    say("STEP open the app again")
    verdict("the app quits after all this", recall.quit())
    recall.open(6)
    search(recall, "first search after opening again", "ottilie", ["garden-team", "shed roof"], 2, FIRST_MS)
    recall.quit()
    crashes = [p.name for p in pathlib.Path.home().joinpath("Library/Logs/DiagnosticReports").glob("Recall*") if p.stat().st_mtime > began]
    verdict("no crash reports", not crashes, " ".join(crashes))
    log = (work / "app.log").read_text(errors="replace").strip()
    if log:
        say("SAY app log |", log[-300:].replace("\n", " / "))
    say(f"TOOK {time.time() - began:.0f} s")


def again():
    recall = Recall()
    recall.keys()
    recall.open()
    for title in ("Start recording", "Done"):
        recall.eyes("press", title)
        time.sleep(2)
    recall.quit()
    say(" ", run(TOOL, "fill", recall.data, limit=120))
    recall.open(6)
    recall.eyes("open")
    began = time.time()
    chosen = [c for c in CASES if c[1] in ("invoice", "invoi", "Ottilie", "ottilie brandt", "harbor print", "plumber", "rope", "lighthouse")]
    times = []
    for turn in range(9):
        for name, words, wanted, top in chosen:
            found = recall.eyes("type", words, "15")
            steps = found.get("steps", [])
            right = next((s["ms"] for s in steps if (place(s, wanted) or 99) <= top), None)
            at = round(time.time() - began)
            if found.get("same") is not True:
                verdict(f"{words} at {at} s", False, brief(found), tested=False)
                continue
            times.append(right if right is not None else 10**6)
            say("TIME", at, words, "right after", right, "ms, still changing until", found.get("done_ms"), "ms")
            if found.get("done_ms", 10**6) > 1000:
                for s in steps[-6:]:
                    say("  STEP", json.dumps(s, ensure_ascii=False)[:700])
            if right is None or right > SLOW_MS:
                verdict(f"{words} at {at} s", False, f"right after {right} ms")
        time.sleep(4)
    times.sort()
    if times:
        say("SAY", len(times), "searches, right result after: middle", times[len(times) // 2], "ms, slowest", times[-3:])
    verdict("the app keeps running", recall.alive())
    recall.quit()


if sys.argv[2] == "check":
    say("PLAN", len(CASES), "cases with a rule,", len(NOTED), "only noted")
    sys.exit(0)
try:
    again() if sys.argv[2] == "again" else main()
finally:
    subprocess.run(["/usr/bin/pkill", "-x", "RecallApp"])
    say("FAILED", len(problems), *(f"[{p}]" for p in problems))
    say("FAILED TO TEST", len(untested), *(f"[{p}]" for p in untested))
sys.exit(1 if problems or untested else 0)
