import argparse, collections, json, math, pathlib, re, sys

STOPS = {
    "CRASH REPORT": "a crash", "CRASHED WHILE QUITTING": "a crash", "ENDED BY ITSELF": "Recall ended by itself",
    "COMMAND CRASHED": "a crash of the command line tool", "DELETE CRASHED": "a crash of the command line tool", "REPORT": "a crash report nobody could read",
    "HISTORY DAMAGED": "damaged history", "HISTORY NOT OPEN": "history did not open", "SAVED ROWS LOST": "finished saves are missing",
    "TOO MANY ROWS": "more rows than were saved", "OLD HISTORY CHANGED": "old history changed", "CHECK FAILED": "history could not be checked",
    "CANNOT COUNT OLD ROWS": "history could not be checked", "PAUSE KEPT RECORDING": "a pause kept recording",
    "HIDDEN SHOWN IN AN ANSWER": "something hidden in an answer", "MACOS ASKS": "macOS asked something",
}
STUCK = {"DID NOT QUIT", "FORCE-QUIT DID NOT END IT"}
COMPARED = {"HANG", "SLOW QUIT", "SECOND COPY STAYED OPEN"}
EARLY = ("THE HISTORY CANNOT BE CHECKED", "TOO MANY PROBLEMS", "THIS MAC IS REALLY LOCKED", "WINDOW NOT BUILT")
DRIVER = "AppleVideoToolboxParavirtualizationDriver::"
KNOWN_CAUSES = {
    "video driver hang": {
        "excuses": "a quit stuck over 45 s",
        "reason": "Apple's video driver for virtual Macs waits for its host after Recall has finished. Real Macs don't use it",
        "proof": "from the same job and process: the last step of Recall's own quit, and the driver in the kernel's view",
        "before": (3, 2200),
    },
}
NIGHT = ["build-use", "quits-1", "quits-2", "fresh", "big", "permissions", "opens-macos-15", "opens-xcode-27", "storage"]
PLANS = {"quits-1": ("quits", 60, 500), "quits-2": ("quits", 60, 500), "quits-3": ("quits", 60, 500), "fresh": ("fresh", 60, 55), "big": ("big", 80, 64), "permissions": ("permissions", 30, 24)}
HELD = "RECALL IS STILL THERE"
PARTS = ("first", "picture", "timeline", "delete", "spoken", "stay")


class Verdict:
    def __init__(self, job):
        self.program = None
        self.job, self.stops, self.open, self.named, self.notes, self.numbers = job, [], [], [], [], {}

    @property
    def word(self):
        return "STOPS" if self.stops else "OPEN" if self.open else "NAMED" if self.named else "GOOD"


def problems_in(lines):
    kinds = sorted([*STOPS, *STUCK, *COMPARED], key=len, reverse=True)
    for number, line in enumerate(lines):
        found = re.match(r"PROBLEM (.+?) at (\d+) s(?: (.*))?$", line)
        if found:
            kind = next((kind for kind in kinds if found[1] == kind), found[1])
            yield number, kind, found[3] or ""
        elif line.startswith("PROBLEM "):
            yield number, "UNREADABLE", line


def process_part(text, pid):
    for part in re.split(r"(?m)^(?=\s*Process: )", text)[1:]:
        if f"[{pid}]" in part.splitlines()[0]:
            return re.split(r"(?m)^\s*Binary Images:", part)[0]
    return ""


def quit_finished(block):
    words = [found[1] for line in block if (found := re.search(r"QUITLOG [\d.]+ (.*)", line))]
    asked = [number for number, word in enumerate(words) if word.startswith("quit asked")]
    return bool(asked) and words[-1].strip() == "leaving"


def look_blocks(lines):
    for number, line in enumerate(lines):
        found = re.match(r"\s+LOOK .* pid (\d+)", line)
        if found:
            end = next((later for later in range(number + 1, len(lines)) if re.match(r"\s+LOOK |PROBLEM ", lines[later])), len(lines))
            yield number, int(found[1]), lines[number:end]


def judge_stuck(verdict, lines, folder, stuck):
    blocks = list(look_blocks(lines))
    dumps = [path.read_text(errors="replace") for path in sorted(folder.rglob("spindump-*.txt"))]
    used = set()
    for number, kind, text in stuck:
        if kind != "DID NOT QUIT":
            continue
        named = re.search(r"pid (\d+)", text)
        near = [pid for at, pid, _ in blocks if at > number and pid not in used] or [pid for at, pid, _ in blocks if at < number and pid not in used][::-1]
        pid = int(named[1]) if named else near[0] if near else None
        if pid is None:
            verdict.open.append(f"stuck quit without a picture ({text[:60]})")
            continue
        used.add(pid)
        finished = [quit_finished(block) for _, own, block in blocks if own == pid and any("QUITLOG" in line for line in block)]
        driver = any(DRIVER in process_part(dump, pid) for dump in dumps)
        if finished and finished[-1] and driver:
            verdict.named.append(f"video driver hang, pid {pid}: Recall's own quit had finished and the kernel shows the driver. {KNOWN_CAUSES['video driver hang']['reason']}")
        else:
            verdict.open.append(f"stuck quit, pid {pid}: own quit finished {bool(finished and finished[-1])}, video driver in the kernel's view {driver}")


def summary(lines, start):
    found = [line for line in lines if line.startswith(start)]
    return found[-1] if found else None


def counted(line):
    try:
        return json.loads(line[line.index("{"):])
    except (ValueError, AttributeError):
        return None


def judge_use(verdict, text, folder, old, short):
    lines = text.splitlines()
    plan = re.search(r"(?m)^PLAN (\w+) ", text)
    plan = plan[1] if plan else None
    did, total, ended = counted(summary(lines, "DID ")), summary(lines, "PROBLEMS "), summary(lines, "HOUR FINISHED ")
    quits = re.match(r"QUITS (\d+) slowest ([\d.]+) s, slowest answer ([\d.]+) s", next((line for line in reversed(lines) if re.match(r"QUITS \d", line)), ""))
    for name, value in (("the plan", plan), ("the count of what it did", did), ("the count of quits", quits), ("the closing summary", total), ("the last line", ended)):
        if not value:
            verdict.stops.append(f"unfinished: {name} is missing")
    if ended and not ended.startswith("HOUR FINISHED 0 "):
        verdict.stops.append(f"the test ended with an error: {ended[:60]}")
    if "Traceback (most recent call last)" in text:
        verdict.stops.append("the test itself broke: " + next((line for line in reversed(lines) if re.match(r"\w*(Error|Exception|Expired)\b", line)), "")[:120])
    held = HELD in text
    wanted, minutes, least = PLANS.get(verdict.job, (None, 0, 0))
    session = re.search(r"(?m)^SESSION (\w+) seed \d+ minutes (\d+)", text)
    if wanted and (plan != wanted or not session or session[1] != wanted):
        verdict.stops.append(f"this is the log of another test: {plan}")
    if wanted and not short:
        if session and int(session[2]) < minutes:
            verdict.open.append(f"planned for {session[2]} minutes, {minutes} are needed")
        needed = 100 if held and plan == "quits" else least
        if quits and int(quits[1]) < needed:
            verdict.open.append(f"only {quits[1]} quits, at least {needed} are needed")
    if held and plan != "quits":
        verdict.open.append("the rest of the job was not done after the stuck quit")
    found = list(problems_in(lines))
    kinds = collections.Counter(kind for _, kind, _ in found)
    told = counted(total) if total else None
    if total and (told is None or sum(told.values()) != len(found) or int(re.match(r"PROBLEMS (\d+)", total)[1]) != len(found)):
        verdict.stops.append(f"the summary says {total[9:80]}, the log shows {len(found)}")
    for kind, number in kinds.items():
        if kind in STOPS:
            shown = next(text for _, one, text in found if one == kind)
            verdict.stops.append(f"{STOPS[kind]}: {number} x {kind}, {shown[:160]}")
        elif kind not in STUCK | COMPARED:
            shown = next(text for _, one, text in found if one == kind)
            verdict.open.append(f"{number} x {kind}, {shown[:160]}")
    if kinds["FORCE-QUIT DID NOT END IT"] > kinds["DID NOT QUIT"]:
        verdict.open.append("a force-quit without a stuck quit before it")
    if kinds["DID NOT QUIT"]:
        judge_stuck(verdict, lines, folder, [item for item in found if item[1] in STUCK])
    for phrase in EARLY:
        if phrase in text:
            verdict.open.append(f"part of it was not done: {phrase.lower()}")
    if re.search(r"(?m)^SCAN .*(EXIT [1-9]|TOO SMALL [1-9])", text):
        verdict.stops.append("the look at the program's code found something")
    slow = [float(found[1]) for found in re.finditer(r"(?m)^  QUIT OVER 5 S by \S+ ([\d.]+) s", text)]
    if did and quits:
        number, slowest, answer = int(quits[1]), float(quits[2]), float(quits[3])
        if slowest >= 45 and "DID NOT QUIT" not in kinds:
            verdict.open.append(f"a quit of {slowest} s without a report")
        if (slowest > 5.05 and not slow) or (slow and slowest < 5):
            verdict.open.append("the counts of slow quits don't fit together")
        verdict.numbers = {"plan": plan, "quits": number, "over 5 s": len(slow), "slowest": slowest, "slowest without stuck": max([took for took in slow if took < 45] or [slowest if slowest < 45 else 5.0]), "hangs": kinds["HANG"], "slowest answer": answer}
        if plan == "quits":
            verdict.numbers["history checks"], verdict.numbers["saves"] = did.get("checked after a quit", 0), did.get("saved by the writer", 0)
            if did.get("checked after a quit", 0) < number - 1 or did.get("saved by the writer", 0) < 50 * did.get("checked after a quit", 0):
                verdict.open.append(f"only {did.get('checked after a quit', 0)} history checks and {did.get('saved by the writer', 0)} saves for {number} quits")
        elif not held:
            state = "recording|needs-permission" if plan == "permissions" else "recording"
            if not re.search(rf"(?m)^  REOPENED ({state}) rows \[\d+, \d+, \d+\]", text) or "HEALTH last" not in text:
                verdict.stops.append("unfinished: the last look at the running app is missing")
        if plan == "big" and not (re.search(r"(?m)^  ALL OLD ROWS \[(\d+),.*\] now \[\1,", text) and did.get("old rows checked")):
            verdict.stops.append("the old history was not compared at the end")
        if not old and plan != "quits" and not held and "HISTORY SOUND at the end" not in text and not kinds["HISTORY DAMAGED"]:
            verdict.open.append("the history was not checked at the end")
        if did.get("planted stuck quit"):
            verdict.notes.append("this run had a planted stuck quit")
        if did.get("macOS note about heavy use"):
            verdict.notes.append(f"macOS noted heavy use {did['macOS note about heavy use']} x")
    if not old:
        if "CHECKS pause hidden steps picture" not in text:
            verdict.stops.append("this log is from a test without the newer checks")
        if plan and plan != "quits" and set(re.findall(r"(?m)^PAUSE CHECK HELD (first|last): ", text)) != {"first", "last"} and not kinds["PAUSE KEPT RECORDING"]:
            verdict.open.append("the pause was not proven twice")
        if "SOUND NOT PROVEN" in text:
            verdict.open.append("sound during a pause was not proven")
        if plan == "big" and set(re.findall(r"(?m)^HIDDEN CHECK CLEAN (first|last): ", text)) != {"first", "last"} and not kinds["HIDDEN SHOWN IN AN ANSWER"]:
            verdict.open.append("hidden things in answers were not checked twice")
        steps = re.findall(r"(?m)^QUIT STEP then for remote access: (\d+) quits, middle ([\d.]+) s, slowest ([\d.]+) s", text)
        if steps:
            verdict.numbers["remote access step"] = f"middle {steps[-1][1]} s, slowest {steps[-1][2]} s, {steps[-1][0]} quits"
        else:
            verdict.open.append("the steps of the quits are missing")


def judge_build(verdict, text):
    scans = dict(re.findall(r"(?m)^SCAN (\w+) (.*)$", text))
    for program in ("RecallApp", "recall"):
        seen = re.search(r"^EXIT 0 records (\d+) code found (\d+) measured (\d+) TOO SMALL 0$", scans.get(program, ""))
        if not seen or int(seen[1]) < 1000 or min(int(seen[2]), int(seen[3])) < 0.95 * int(seen[1]):
            verdict.stops.append(f"the look at {program}'s code: {scans.get(program, 'missing')}")
    if not re.search(r"(?m)^BUILD FINISHED 0 ", text):
        verdict.stops.append("unfinished build")


def judge_opens(verdict, text, old):
    if not old:
        missing = [part for part in PARTS if not re.search(rf"(?m)^ALL RESULT {part}: ", text)]
        if missing or not re.search(r"(?m)^OPENS FINISHED 0 ", text):
            verdict.stops.append(f"unfinished: no closing list for {', '.join(missing) or 'the last line'}")
    steps = re.findall(r"(?m)^(?:\S+Z )?STEP (ok|FAILED): (.*)$", text)
    for word, step in steps:
        if word == "FAILED":
            verdict.stops.append(f"failed: {step[:120]}")
    for found in re.finditer(r"(?m)^(?:\S+Z )?(CRASH REPORTS: .*|STOPPED: macOS is asking.*|NOT RUNNING)$", text):
        verdict.stops.append(found[1][:160])
    for part in PARTS:
        results = set(re.findall(rf"(?m)^(?:\S+Z )?(?:ALL )?RESULT {part}: (.*)$", text))
        if not results:
            verdict.stops.append(f"unfinished: no result for {part}")
        for result in results - {"GOOD"}:
            (verdict.open if "NOT TESTED" in result and "FAILED" not in result else verdict.stops).append(f"{part}: {result[:120]}")
    verdict.numbers = {"steps": len(steps), "quits": sum(step == "quits" and word == "ok" for word, step in steps)}
    if verdict.numbers["quits"] < 8:
        verdict.open.append(f"only {verdict.numbers['quits']} of 8 quits")
    for note in re.findall(r"(?m)^(?:\S+Z )?OTHER REPORTS, not crashes: (.*)$", text):
        verdict.notes.append("macOS note: " + note[:80])


def judge_steps(verdict, text):
    steps = re.findall(r"(?m)^STEP (ok|FAILED|NOT TESTED): (.*)$", text)
    planned = re.search(r"(?m)^STEPS PLANNED (\d+)$", text)
    names = [step for _, step in steps]
    for step in sorted({step for step in names if names.count(step) > 1}):
        verdict.stops.append(f"listed twice: {step[:120]}")
    for word, step in steps:
        if word != "ok":
            (verdict.stops if word == "FAILED" else verdict.open).append(f"{word.lower()}: {step[:160]}")
    for line in re.findall(r"(?m)^(?:PROBLEM|CRASH REPORTS|Traceback|Fatal error|STOPPED|NOT RUNNING).*$", text):
        verdict.stops.append(line[:160])
    if not planned or int(planned[1]) < 1 or len(steps) != int(planned[1]):
        verdict.stops.append(f"unfinished: {len(steps)} steps, planned {planned[1] if planned else 'nobody knows'}")
    if not re.search(r"(?m)^STEPS FINISHED 0 ", text):
        verdict.stops.append("unfinished: the last line is missing")
    verdict.numbers = {"steps": len(steps)}


def judge_storage(verdict, text):
    rounds = re.split(r"(?m)^ROUND \d+$", text)[1:]
    if len(rounds) != 3 or not re.search(r"(?m)^STORAGE FINISHED 0 ", text):
        verdict.stops.append(f"unfinished: {len(rounds)} of 3 rounds, or no last line")
    for number, part in enumerate(rounds, 1):
        for line in re.findall(r"(?m)^.*(?:WRONG|FAILED|TIMED OUT|NOT AS EXPECTED|UNKNOWN STEP|Fatal error).*$", part):
            verdict.stops.append(f"round {number}: {line.strip()[:160]}")
        for wanted in ("only the oldest text went", "the rest", "only as much as needed", "video from the last 24 hours", "long texts after a restart", "everything made is there", "nothing changed after a restart"):
            if not re.search(rf"RIGHT {re.escape(wanted)}", part):
                verdict.stops.append(f"round {number}: nothing said about: {wanted}")
        if len(re.findall(r"(?m)^KNOWN RIGHT files: 0 without a record, 0 records without a file", part)) != 3:
            verdict.stops.append(f"round {number}: files and records were not compared three times")
        for line in re.findall(r"(?m)^(?!KNOWN |TURN |CLEANUP |DATES |FILES ).*(?:rror|malformed|damaged).*$", part)[:5]:
            verdict.open.append(f"round {number}: {line.strip()[:160]}")
        if part.count("STEPS DONE") != 3 or "PART today COMPLETE" not in part:
            verdict.stops.append(f"round {number}: unfinished")
    reports = re.search(r"(?m)^REPORTS ?(.*)$", text)
    names = reports[1].split() if reports else None
    if names is None or any(name.endswith((".ips", ".crash")) for name in names):
        verdict.stops.append(f"crash reports: {names}")
    for name in names or []:
        verdict.notes.append(f"macOS note: {name[:80]}")
    verdict.numbers = {"rounds": len(rounds), "right": len(re.findall("RIGHT ", text))}


def job(path, name, commit, old, short):
    verdict = Verdict(name)
    logs = [log for log in sorted(path.rglob("*.log")) if log.stem == name or log.stem == "job-" + name] if path.is_dir() else []
    if len(logs) != 1:
        verdict.stops.append("no log" if not logs else f"{len(logs)} logs")
        return verdict
    try:
        text = re.sub(r"\x1b\[[0-9;]*[A-Za-z]", "", logs[0].read_bytes().decode("utf-8-sig"))
    except (OSError, UnicodeDecodeError) as error:
        verdict.stops.append(f"the log cannot be read: {type(error).__name__}")
        return verdict
    if commit and re.findall(r"(?m)^APP ([0-9a-f]{40})\b", text)[:1] != [commit]:
        verdict.stops.append("the log is from another version, or doesn't say which")
    verdict.program = (re.findall(r"\bPROGRAM ([0-9a-f]{16})\b", text) or [None])[-1]
    if name == "build-use":
        judge_build(verdict, text)
    elif name.startswith("opens"):
        judge_opens(verdict, text, old)
    elif name.startswith("walk"):
        judge_steps(verdict, text)
    elif name.startswith("storage"):
        judge_storage(verdict, text)
    else:
        judge_use(verdict, text, path, old, short)
    return verdict


def rarer(hits, total, base_hits, base_total):
    together, all_hits = total + base_total, hits + base_hits
    return sum(math.comb(all_hits, k) * math.comb(together - all_hits, total - k) for k in range(hits, min(total, all_hits) + 1)) / math.comb(together, total)


def compare(verdicts, base):
    now = {one.job: one.numbers for one in verdicts if "over 5 s" in one.numbers}
    if not now:
        return False
    tell = []
    print("\nNEXT TO 1.0.1 (0a60703bc, last night)")
    print(f"  {'job':<12} {'quits over 5 s':<24} {'slowest quit':<18} {'hangs over 2 s':<18} slowest answer")
    for name, numbers in now.items():
        then = base.get("quits-1" if name == "quits-3" else name)
        pair = lambda key, unit="": f"{numbers[key]}{unit}, was {then[key]}{unit}" if then else f"{numbers[key]}{unit}"
        both = lambda one: f"{one['over 5 s']} of {one['quits']}"
        print(f"  {name:<12} {both(numbers) + (', was ' + both(then) if then else ''):<24} {pair('slowest without stuck', ' s'):<18} {pair('hangs'):<18} {pair('slowest answer', ' s')}")
        if not then:
            tell.append(f"{name}: no numbers from last night to compare with")
        if then and numbers["slowest answer"] > then["slowest answer"] + 15:
            tell.append(f"{name}: slowest answer {numbers['slowest answer']} s, was {then['slowest answer']} s")
        if then and numbers["plan"] != "quits" and numbers["slowest without stuck"] > 2 * then["slowest without stuck"]:
            tell.append(f"{name}: slowest quit {numbers['slowest without stuck']} s, was {then['slowest without stuck']} s in the same job")
        if then and numbers["quits"] and then["quits"] and numbers["hangs"] > then["hangs"]:
            mean = then["hangs"] * numbers["quits"] / then["quits"]
            if numbers["hangs"] > mean + 3 * math.sqrt(mean) + 1:
                tell.append(f"{name}: {numbers['hangs']} hangs, {mean:.0f} expected")
        if numbers["plan"] == "quits" and numbers["slowest without stuck"] > 5:
            tell.append(f"{name}: a quit of {numbers['slowest without stuck']} s, was {then['slowest without stuck'] if then else '?'} s")
        if "remote access step" in numbers:
            print(f"  {'':<12} wait for remote access after all parts were idle: {numbers['remote access step']}")
    use = [name for name in now if now[name]["plan"] != "quits" and name in base]
    if use:
        hits, total = (sum(now[name][key] for name in use) for key in ("over 5 s", "quits"))
        then_hits, then_total = (sum(base[name][key] for name in use) for key in ("over 5 s", "quits"))
        slowest, before = max(now[name]["slowest without stuck"] for name in use), max(one["slowest without stuck"] for name, one in base.items() if one["plan"] != "quits")
        chance = rarer(hits, total, then_hits, then_total)
        print(f"  general use together: {hits} of {total} over 5 s, was {then_hits} of {then_total}; slowest {slowest} s, was {before} s; chance of so many without a change {chance:.0%}")
        if slowest > before:
            tell.append(f"slowest quit {slowest} s, was {before} s")
        if chance < 0.05:
            tell.append(f"more quits over 5 s: {hits} of {total}, was {then_hits} of {then_total}")
    for line in tell:
        print("  TELL HUNTERS AT ONCE:", line)
    return bool(tell)


parser = argparse.ArgumentParser()
parser.add_argument("folder", type=pathlib.Path)
parser.add_argument("jobs", nargs="*")
parser.add_argument("--commit", default="")
parser.add_argument("--old", action="store_true")
parser.add_argument("--short", action="store_true")
parser.add_argument("--numbers", action="store_true")
parser.add_argument("--base", type=pathlib.Path, default=pathlib.Path(__file__).with_name("last-night.json"))
options = parser.parse_args()
if not options.old and not re.fullmatch("[0-9a-f]{40}", options.commit):
    sys.exit("Say which version was tested: --commit and all 40 characters. --old is only for logs from before December 24.")
verdicts = [job(options.folder / name, name, options.commit, options.old, options.short) for name in options.jobs or NIGHT]
if options.numbers:
    print(json.dumps({one.job: one.numbers for one in verdicts}, indent=1))
    sys.exit()
built = next((one.program for one in verdicts if one.job == "build-use"), None)
for one in verdicts:
    if not options.old and one.job in PLANS and (not one.program or built and one.program != built or not built and "build-use" in (options.jobs or NIGHT)):
        one.stops.append("it did not run the program that was built")
pair = [one for one in verdicts if one.job in ("quits-1", "quits-2", "quits-3")]
done = sum(one.numbers.get("quits", 0) for one in pair)
if not options.old and not options.short and len(pair) >= 2 and done < 600:
    pair[-1].open.append(f"the quit jobs together only did {done} quits, at least 600 are needed")
counts = [(sum("stuck quit" in text or "video driver hang" in text for text in one.named + one.open if "quits" in one.numbers), one.numbers["quits"]) for one in verdicts if one.numbers.get("plan") == "quits"]
stuck, all_quits = (sum(column) for column in zip(*counts)) if counts else (0, 0)
left_out = [name for name in NIGHT if name not in options.jobs] if options.jobs else []
for one in verdicts:
    print(f"{one.word:<6} {one.job}  {json.dumps(one.numbers) if one.numbers else ''}")
    for label, texts in (("stops", one.stops), ("open", one.open), ("named", one.named), ("note", one.notes)):
        for text in texts:
            print(f"       {label}: {text}")
base = json.loads(options.base.read_text()) if options.base.exists() else {}
tell = compare(verdicts, base)
if all_quits:
    before, among = KNOWN_CAUSES["video driver hang"]["before"]
    chance = rarer(stuck, all_quits, before, among) if stuck else 1
    print(f"  stuck quits in the quit jobs: {stuck} in {all_quits} quits, 1.0.1 had {before} in about {among}; chance of so many without a change {chance:.0%}")
    if not options.old and len(pair) >= 2 and 600 <= done < 1000:
        print("  under 1,000 quits: start one more quit job, quits-3, if it can end by 8:30 PM. This doesn't hold the result back")
    if chance < 0.05:
        tell = True
        print("  TELL HUNTERS AT ONCE: more stuck quits than on 1.0.1")
    if not any("crash" in text for one in verdicts for text in one.stops):
        print(f"  no crash in {all_quits} quits: one that happens in 1 of {max(1, all_quits // 3)} quits or more would very likely (95%) have shown, a rarer one may not")
words = collections.Counter(one.word for one in verdicts)
print(f"\nALL {len(verdicts)} JOBS: " + ", ".join(f"{number} {word}" for word, number in words.items()) + (", slower than 1.0.1" if tell else "") + (". SHORT TRY, NOT FOR A RELEASE" if options.short else f". NOT THE WHOLE NIGHT, missing: {', '.join(left_out)}" if left_out and not options.old else ""))
sys.exit(1 if words["STOPS"] or words["OPEN"] else 3 if tell else 4 if options.short or left_out and not all(name.startswith("walk") for name in options.jobs) else 0)
