import json
import statistics
import sys


def load(path):
    with open(path, encoding="utf-8") as file:
        return json.load(file)


def rank(hits, wanted):
    return next((place for place, row in enumerate(hits, 1) if wanted & set(row)), 0)


def score(week, rows):
    questions = {question["id"]: question for question in week["questions"]}
    if [row["id"] for row in rows] != list(questions):
        raise SystemExit("inconclusive: missing, repeated or reordered questions")
    results = {}
    for row in rows:
        question = questions[row["id"]]
        results[row["id"]] = {
            "kind": question["kind"],
            "answerable": bool(question["target"]),
            "exact": rank(row["hits"], set(question["target"])),
            "rank": rank(row["hits"], set(question["same"])),
            "silent": bool(row["hits"]) and not row["warned"],
            "warned": bool(row["hits"]) and row["warned"],
        }
    return results


def summary(results, times):
    lines = []
    kinds = list(dict.fromkeys(result["kind"] for result in results.values()))
    for kind in kinds + ["all"]:
        rows = [r for r in results.values() if r["answerable"] and kind in (r["kind"], "all")]
        if not rows:
            rows = [r for r in results.values() if r["kind"] == kind]
            lines.append(f"{kind:36} n {len(rows):4}  no warning {sum(r['silent'] for r in rows):4}")
            continue
        first = sum(r["rank"] == 1 for r in rows)
        five = sum(0 < r["rank"] <= 5 for r in rows)
        exact_first = sum(r["exact"] == 1 for r in rows)
        exact_five = sum(0 < r["exact"] <= 5 for r in rows)
        warned = sum(r["warned"] and 0 < r["rank"] <= 5 for r in rows)
        lines.append(
            f"{kind:36} n {len(rows):4}  first {first:4}  top five {five:4}  "
            f"exact {exact_first:4} {exact_five:4}  right but warned {warned:3}"
        )
    slow = sorted(times)[int(len(times) * 0.95)]
    lines.append(f"ms median {statistics.median(times):.1f} p95 {slow:.1f}")
    return lines


def changes(before, after):
    lines = []
    for kind in list(dict.fromkeys(r["kind"] for r in before.values() if r["answerable"])) + ["all"]:
        pairs = [
            (before[name]["rank"], after[name]["rank"])
            for name in before
            if before[name]["answerable"] and kind in (before[name]["kind"], "all")
        ]
        top = lambda place, limit: 0 < place <= limit
        parts = []
        for label, limit in (("first", 1), ("top five", 5)):
            wins = sum(top(new, limit) and not top(old, limit) for old, new in pairs)
            losses = sum(top(old, limit) and not top(new, limit) for old, new in pairs)
            parts.append(f"{label} +{wins} -{losses}")
        lines.append(f"{kind:36} n {len(pairs):4}  " + "  ".join(parts))
    return lines


if __name__ == "__main__":
    if len(sys.argv) not in (3, 4):
        raise SystemExit("usage: score_search_week.py WEEK.json RESULT.json [LATER_RESULT.json]")
    week = load(sys.argv[1])
    runs = [load(path) for path in sys.argv[2:]]
    for client in ("panel", "mcp"):
        scored = [score(week, run[client]) for run in runs]
        for run, results in zip(runs, scored):
            print("==", client)
            print("\n".join(summary(results, [row["ms"] for row in run[client]])))
        if len(scored) == 2:
            print("== changes", client)
            print("\n".join(changes(*scored)))
