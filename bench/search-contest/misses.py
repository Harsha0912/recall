import collections
import json
import statistics
import sys

OTHER = ("other words", "other heard", "other seen")
STEPS = (5, 30, 100, 500, 2_000)


def main(result, answers):
    key = {q["id"]: q for q in json.load(open(answers, encoding="utf-8"))}
    found = {}
    for line in open(result, encoding="utf-8"):
        if line.startswith("T "):
            _, name, screen, speech = line.split()
            found[name] = [tuple(map(float, part.split(","))) for part in (screen, speech)]
    if set(found) != set(key):
        raise SystemExit("inconclusive: different questions")
    groups = collections.defaultdict(list)
    for name, question in key.items():
        if question.get("extra"):
            continue
        kind = question["kind"]
        need = question["needs"]
        if not question["answer"]:
            groups["no answer"].append((0, 0, max(row[2] for row in found[name])))
        elif need in (["screen"], ["speech"]):
            place, mine, best = found[name][need == ["speech"]]
            groups[("OTHER WORDING" if kind in OTHER else "the rest") + ", " + need[0]].append(
                (place, mine, best)
            )
    for name, rows in sorted(groups.items()):
        if name == "no answer":
            best = sorted(row[2] for row in rows)
            print(f"{name:24} n {len(rows):3} best similarity middle {statistics.median(best):.3f} top {best[-1]:.3f}")
            continue
        ranks = [row[0] for row in rows]
        within = "  ".join(f"<={step} {sum(0 < r <= step for r in ranks):3}" for step in STEPS)
        print(
            f"{name:24} n {len(rows):3} {within}  middle rank {statistics.median(ranks):6.0f}"
            f"  similarity right {statistics.median(r[1] for r in rows):.3f} best {statistics.median(r[2] for r in rows):.3f}"
        )


if __name__ == "__main__":
    main(*sys.argv[1:])
