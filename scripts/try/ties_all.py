import datetime
import math
import pathlib
import re
import statistics
import sys

ALLOWANCE = 2.0
SLOWER = 1.0
ENOUGH = 12
ENOUGH_TEXTS = 84
CHANCE = 0.05
NAMES = {"old": "1.0.2", "new": "1.0.3"}


def started(folder):
    found, current = {}, None
    log = folder / "recall-log.txt"
    for line in log.read_text(errors="replace").splitlines() if log.exists() else []:
        if "launched, data folder" in line:
            number = re.search(r"/data-(\d+)", line)
            current = number[1] if number else None
        elif current and re.search(r"started \d+ sources", line):
            at = datetime.datetime.strptime(line[:23], "%Y-%m-%d %H:%M:%S.%f")
            found.setdefault(current, at.replace(tzinfo=datetime.timezone.utc).timestamp())
    return found


def texts(folder):
    rounds, opened, closed, begun = {}, {}, {}, started(folder)
    for line in (folder / "events.txt").read_text().splitlines():
        _, kind, number, *rest = line.split("\t")
        if kind == "round":
            rounds[number] = rest
        elif kind == "closed":
            closed[number] = float(rest[2])
        else:
            opened.setdefault(number, []).append(rest)
    for number, (version, disks, *_) in rounds.items():
        path = folder / f"rows-{number}.txt"
        rows = [line.split("\t") for line in path.read_text().splitlines()] if path.exists() else []
        moments = [(int(r[1]), float(r[2]), r[4]) for r in rows if r[0] == "MOMENT"]
        pictures = [(float(r[2]), int(r[3])) for r in rows if r[0] == "PICTURE"]
        if not rows or number not in closed:
            yield {"version": version, "skipped": f"round {number}"}
            continue
        ends = [float(t[2]) for t in opened[number][1:]] + [closed[number]]
        for (word, how, at, shown), end in zip(opened[number], ends):
            own = next((m for m in moments if m[2].startswith(f"note-{word}-")), None)
            if shown == "none" or own is None:
                yield {"version": version, "skipped": f"round {number} {word}, window {shown}"}
                continue
            mine = [p for p in pictures if float(shown) <= p[0] < end]
            before = any(m[1] < float(shown) for m in moments)
            yield {
                "version": version, "kind": f"{word}, {'disks' if disks == 'yes' else 'no disks'}", "how": how,
                "read": own[1] - float(at), "clock": own[1] - begun[number] if number in begun else None,
                "picture": mine[0][0] - float(at) if mine else None, "before": before,
                "wrong": before and any(own[1] - p[0] > ALLOWANCE and p[1] != own[0] for p in mine),
            }


def shown(values):
    values = [v for v in values if v is not None]
    return f"{statistics.median(values):5.1f}" if values else " none"


def chance(new, new_all, old, old_all):
    wrong, whole = new + old, new_all + old_all
    ways = math.comb(whole, wrong)
    return sum(math.comb(new_all, k) * math.comb(old_all, wrong - k) for k in range(new, min(new_all, wrong) + 1)) / ways


def starts(folder):
    counts = {}
    for path in sorted(pathlib.Path(folder).rglob("events.txt")):
        rounds = [line.split("\t") for line in path.read_text().splitlines() if line.split("\t")[1] == "round"]
        for _, _, number, version, disks, *_ in rounds:
            if int(number) % 2:
                counts.setdefault((path.parent, disks), {"old": 0, "new": 0})[version] += 1
    return counts


def main(folder):
    found = [t for events in sorted(pathlib.Path(folder).rglob("events.txt")) for t in texts(events.parent)]
    good = {v: [t for t in found if t["version"] == v and "skipped" not in t] for v in NAMES}
    print("THE RULES WERE SET BEFORE THE RUN, only this run counts")
    print(f"  slower: in any one of the four natural kinds, the middle of 1.0.3 is more than {SLOWER} s later. At least {ENOUGH} reads per kind and version")
    print(f"  more wrong ties: a one-sided Fisher test over all texts gives less than {CHANCE:.0%}. At least {ENOUGH_TEXTS} texts per version")
    print("  a text without a saved picture in 1.0.3 is no pass")
    for t in found:
        if "skipped" in t:
            print(f"NOT COUNTED {NAMES[t['version']]}: {t['skipped']}")
    for number, ((_, disks), count) in enumerate(starts(folder).items()):
        print(f"PAIRS on Mac {number // 2 + 1}, disks={disks}: 1.0.2 first {count['old']}, 1.0.3 first {count['new']}")
    slower, few = [], []
    print("KIND, middle in seconds 1.0.2 / 1.0.3: words read after opening, words read after recording began, first picture after opening")
    kinds = [("natural", f"{word}, {disks}") for word in ("marigold", "juniper") for disks in ("no disks", "disks")]
    for how, kind in kinds + [("frozen", "saffron, no disks"), ("frozen", "saffron, disks")]:
        old, new = ([t for t in good[v] if t["kind"] == kind and t["how"] == how] for v in NAMES)
        print(f"  {how} {kind:18} " + "   ".join(f"{shown(t[k] for t in old)} /{shown(t[k] for t in new)}" for k in ("read", "clock", "picture"))
              + f"   reads {len(old)} / {len(new)}, wrong ties {sum(t['wrong'] for t in old)} / {sum(t['wrong'] for t in new)}")
        if how == "natural" and min(len(old), len(new)) < ENOUGH:
            few.append(kind)
        elif how == "natural" and statistics.median(t["read"] for t in new) - statistics.median(t["read"] for t in old) > SLOWER:
            slower.append(kind)
    counts = {v: len(good[v]) for v in NAMES}
    wrong = {v: sum(t["wrong"] for t in good[v]) for v in NAMES}
    bare = {v: sum(t["picture"] is None for t in good[v]) for v in NAMES}
    odds = chance(wrong["new"], counts["new"], wrong["old"], counts["old"]) if all(counts.values()) else 1
    print(f"READING: slower in {'; '.join(slower) or 'none'}, too few reads in {'; '.join(few) or 'none'}")
    print(f"WRONG TIES: 1.0.2 {wrong['old']} of {counts['old']}, 1.0.3 {wrong['new']} of {counts['new']}, chance {odds:.1%}")
    print(f"NO PICTURE SAVED: 1.0.2 {bare['old']}, 1.0.3 {bare['new']}")
    enough = min(counts.values()) >= ENOUGH_TEXTS
    if slower:
        answer = "SLOWER"
    elif enough and odds < CHANCE:
        answer = "MORE WRONG TIES"
    elif few or not enough or bare["new"]:
        answer = "UNCLEAR"
    else:
        answer = "PASS"
    print(f"ANSWER: {answer}")


main(sys.argv[1])
