import json
import statistics
import sys


def read(path):
    return [json.loads(line) for line in open(path, encoding="utf-8")]


def main(name, first, second, answers):
    key = {row["id"]: row for row in json.load(open(answers, encoding="utf-8"))}
    old, new = read(first), read(second)
    if [row["id"] for row in old] != [row["id"] for row in new] or not old:
        raise SystemExit("inconclusive: different questions")
    differ = [(a, b) for a, b in zip(old, new) if a["hits"] != b["hits"]]
    order = sum(sorted(a["hits"]) == sorted(b["hits"]) for a, b in differ)
    print("SAME", name, "questions", len(old), "with results", sum(bool(a["hits"]) for a in old), "differ", len(differ), "only in order", order)
    for a, b in differ[:25]:
        place = next((n for n, (x, y) in enumerate(zip(a["hits"], b["hits"]), 1) if x != y), min(len(a["hits"]), len(b["hits"])) + 1)
        print("DIFFERS", name, a["id"], repr(key[a["id"]]["q"]), "from place", place, "sizes", len(a["hits"]), len(b["hits"]))
    for label, rows in (("one", old), ("two", new)):
        times = sorted(row["ms"] for row in rows[1:])
        print("MS", name, label, "middle", round(statistics.median(times)), "p95", round(times[int(len(times) * 0.95)]), "worst", round(times[-1]))


if __name__ == "__main__":
    main(*sys.argv[1:])
