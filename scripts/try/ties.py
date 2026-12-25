import pathlib
import statistics
import sys

ALLOWANCE = 2.0
SLOWER = 1.0
ENOUGH_READS = 12
NAMES = {"old": "1.0.2", "new": "1.0.3"}


def middle(values):
    return f"{statistics.median(values):.1f} s" if values else "none"


def main(folder):
    folder = pathlib.Path(folder)
    rounds, texts, closed = {}, {}, {}
    for line in (folder / "events.txt").read_text().splitlines():
        _, kind, number, *rest = line.split("\t")
        if kind == "round":
            rounds[number] = rest
        elif kind == "closed":
            closed[number] = float(rest[2])
        else:
            texts.setdefault(number, []).append(rest)
    reads = {v: {"natural": [], "frozen": []} for v in NAMES}
    late = dict.fromkeys(NAMES, 0)
    wrong = dict.fromkeys(NAMES, 0)
    bare = dict.fromkeys(NAMES, 0)
    broken = dict.fromkeys(NAMES, 0)
    seen = dict.fromkeys(NAMES, 0)
    for number, (version, disks, *_) in rounds.items():
        path = folder / f"rows-{number}.txt"
        rows = [line.split("\t") for line in path.read_text().splitlines()] if path.exists() else []
        moments = [(int(r[1]), float(r[2]), r[3], r[4]) for r in rows if r[0] == "MOMENT"]
        pictures = [(float(r[2]), int(r[3])) for r in rows if r[0] == "PICTURE"]
        print(f"\nROUND {number} {NAMES[version]} disks={disks}: {len(moments)} moments, {len(pictures)} pictures")
        if not rows or number not in closed:
            print("  NOT COUNTED")
            continue
        titles = {m[0]: m[3] or m[2] for m in moments}
        ends = [float(t[2]) for t in texts[number][1:]] + [closed[number]]
        for (word, how, opened, shown), end in zip(texts[number], ends):
            opened = float(opened)
            own = next((m for m in moments if m[3].startswith(f"note-{word}-")), None)
            if shown == "none" or own is None:
                print(f"  {word} {how}: window {shown}, read {'never' if own is None else 'yes'}. NOT COUNTED")
                continue
            shown, read = float(shown), own[1]
            seen[version] += 1
            reads[version][how].append(read - opened)
            mine = [p for p in pictures if shown <= p[0] < end]
            first = next((m for m in moments if m[1] < shown), None)
            print(f"  {word} {how}: window after {shown - opened:.1f} s, words read after {read - opened:.1f} s, moment before: {'yes' if first else 'no'}")
            if not mine:
                bare[version] += 1
                print("    NO PICTURE SAVED")
            for at, tied in mine:
                expected = max((m for m in moments if m[1] <= at + ALLOWANCE), key=lambda m: m[1], default=(0,))[0]
                note = "" if tied == own[0] else "  WRONG MOMENT" if tied else "  NO MOMENT"
                if tied != expected:
                    broken[version] += 1
                    note += "  NOT WHAT THE 2 SECOND RULE SAYS"
                print(f"    picture after {at - opened:.1f} s, {read - at:+.1f} s until the words, tied to {titles.get(tied, 'nothing')}{note}")
            early = [p for p in mine if read - p[0] > ALLOWANCE]
            if early and first:
                late[version] += 1
                wrong[version] += any(p[1] != own[0] for p in early)
    print("\nTHE RULES WERE SET BEFORE THE RUN")
    print(f"  slower: the middle of 1.0.3 is more than {SLOWER} s above 1.0.2, with at least {ENOUGH_READS} natural reads each")
    print("  the same fault: a picture more than 2 s before the words hangs on the moment before, in both versions")
    for version, name in NAMES.items():
        natural, frozen = reads[version]["natural"], reads[version]["frozen"]
        print(f"VERSION {name}: {seen[version]} texts, {late[version]} with a picture over 2 s before the words, wrong moment in {wrong[version]} of them, "
              f"no picture saved for {bare[version]}, ties against the rule {broken[version]}")
        print(f"  natural reads: middle {middle(natural)}, all {' '.join(f'{v:.1f}' for v in natural)}")
        print(f"  frozen reads: middle {middle(frozen)}, all {' '.join(f'{v:.1f}' for v in frozen)}")
    old, new = reads["old"]["natural"], reads["new"]["natural"]
    if min(len(old), len(new)) < ENOUGH_READS:
        print("ANSWER reading: TOO FEW READS")
    else:
        gap = statistics.median(new) - statistics.median(old)
        print(f"ANSWER reading: 1.0.3 is {'SLOWER' if gap > SLOWER else 'NOT SLOWER'}, {gap:+.1f} s in the middle")
    if not late["old"] or not late["new"]:
        print("ANSWER fault: PROVES NOTHING, a version had no late read")
    elif wrong["old"] and wrong["new"]:
        print("ANSWER fault: BOTH VERSIONS tie a picture to the wrong moment")
    else:
        print(f"ANSWER fault: ONLY {'1.0.3' if wrong['new'] else '1.0.2' if wrong['old'] else 'NEITHER'}")
    print(f"ANSWER pictures: {'SAVED for every text in both' if not any(bare.values()) else 'MISSING, 1.0.2: %d, 1.0.3: %d' % (bare['old'], bare['new'])}")


main(sys.argv[1])
