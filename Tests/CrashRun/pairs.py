import math
import pathlib
import re
import statistics
import sys

NAMES = {"old": "1.0.2", "new": "1.0.3"}
SLOW, ENOUGH, ENOUGH_SLOW, CHANCE = 5.0, 160, 5, 0.05
LINE = re.compile(r"^ROUND (\d+) (old|new) (quit|menu) TOOK ([\d.]+) before (\S+) after (\S+) (reached|NOT REACHED) code (\S+), (.*)", re.M)


def chance(new, new_all, old, old_all):
    slow, whole = new + old, new_all + old_all
    return sum(math.comb(new_all, k) * math.comb(old_all, slow - k) for k in range(new, min(new_all, slow) + 1)) / math.comb(whole, slow)


def main(folder):
    print("THE RULES WERE SET BEFORE THE RUN")
    print(f"  slow: over {SLOW:.0f} s from the click until the process is gone, a Recall that has to be killed counts as slow")
    print(f"  slower: a one-sided Fisher test gives less than {CHANCE:.0%}. Unclear: fewer than {ENOUGH} quits in one version or fewer than {ENOUGH_SLOW} slow ones in both together")
    print("  a quit that never reached Recall counts only if it took over the limit, then as slow")
    rounds, out = [], {v: 0 for v in NAMES}
    for path in sorted(pathlib.Path(folder).rglob("pairs.log")):
        text, mac = path.read_text(errors="replace"), len({r["mac"] for r in rounds}) + 1
        found = LINE.findall(text)
        lost = re.findall(r"^ROUND \d+ (old|new) .*NOT COUNTED.*", text, re.M)
        for version in lost:
            out[version] += 1
        first = {}
        for number, version, how, took, before, after, reached, code, shown in found:
            first.setdefault((number, how), version)
            slow = float(took) > SLOW
            if reached != "reached" and not slow:
                out[version] += 1
                continue
            rounds.append(dict(mac=mac, version=version, how=how, took=float(took), before=before, after=after, slow=slow, call="system recording" in shown, killed=code == "-9", crashed=code not in ("0", "-9", "-15")))
        kinds = [f"{how} {NAMES[v]} first {sum(a == v and h == how for (_, h), a in first.items())}" for how in ("quit", "menu") for v in NAMES]
        print(f"MAC {mac} {path.parent.name}: {', '.join(kinds)}, not counted before the quit {len(lost)}, finished {'PAIRS FINISHED' in text}")
        for line in re.findall(r"^(?:PROVED|STOPPED|SETUP DONE).*", text, re.M):
            print("  ", line[:260])
        missed = re.findall(r'"(menu [^"]* not reached)": (\d+)', text)
        print("   menu clicks that did not arrive:", ", ".join(f"{name} {count}" for name, count in missed) or "none")
        for line in re.findall(r"^PROBLEM (?!HANG|SLOW QUIT).*|^HISTORY .*", text, re.M):
            print("  ", line[:200])
    counts = {}
    for version, name in NAMES.items():
        mine = [r for r in rounds if r["version"] == version]
        slow = [r for r in mine if r["slow"]]
        counts[version] = (len(slow), len(mine))
        print(f"VERSION {name}: {len(slow)} slow of {len(mine)} quits, middle {statistics.median([r['took'] for r in mine] or [0]):.1f} s, slowest {max([r['took'] for r in mine], default=0):.1f} s, killed {sum(r['killed'] for r in mine)}, crashed {sum(r['crashed'] for r in mine)}, not counted {out[version]}, sound recorded in the call {sum(r['call'] for r in mine)}")
        for how in ("quit", "menu"):
            part = [r for r in mine if r["how"] == how]
            print(f"  by {how}: {sum(r['slow'] for r in part)} slow of {len(part)}")
        print("  slow ones, total/before Recall began to quit/after: " + (" ".join(f"{r['took']:.1f}/{r['before']}/{r['after']}" for r in sorted(slow, key=lambda r: -r["took"])) or "none"))
        for part in ("before", "after"):
            known = [float(r[part]) for r in mine if r[part] != "?"]
            print(f"  {part}: middle {statistics.median(known or [0]):.1f} s, longest {max(known, default=0):.1f} s, over 5 s {sum(v > 5 for v in known)} of {len(known)}")
    (old, old_all), (new, new_all) = counts["old"], counts["new"]
    odds = chance(new, new_all, old, old_all) if old_all and new_all else 1
    print(f"CHANCE of so many slow ones in 1.0.3 without a change: {odds:.1%}")
    if odds < CHANCE:
        answer = "SLOWER"
    elif min(old_all, new_all) < ENOUGH or old + new < ENOUGH_SLOW:
        answer = "UNCLEAR"
    else:
        answer = "PASS"
    print(f"ANSWER: {answer}")


main(sys.argv[1])
