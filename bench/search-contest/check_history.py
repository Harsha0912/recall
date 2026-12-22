import collections
import json
import sys


def main(history, answers):
    key = json.load(open(answers, encoding="utf-8"))
    if len({row["id"] for row in key}) != len(key):
        raise SystemExit("two questions share an id")
    windows = {row["m"]: (row["from"], row["to"]) for row in key if row["m"].startswith("m")}
    spans = sorted(windows.values())
    foreign = strayed = unordered = 0
    seen, last, spot = collections.Counter(), 0, 0
    for line in open(history, encoding="utf-8"):
        row = json.loads(line)
        at = row["at"]
        unordered += at < last
        last = at
        while spot < len(spans) and spans[spot][1] + 1 < at:
            spot += 1
        within = spot < len(spans) and spans[spot][0] - 1 <= at
        if row["m"]:
            seen[row["m"]] += 1
            first, end = windows[row["m"]]
            strayed += not first - 1 <= at <= end + 1
        else:
            foreign += within
    good = not (foreign or strayed or unordered) and set(seen) == set(windows)
    print("CHECK moments", len(seen), "foreign", foreign, "strayed", strayed, "unordered", unordered)
    return 0 if good else 1


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
