import json
import statistics
import sys


def load(path):
    with open(path, encoding="utf-8") as file:
        return json.load(file)


def judged(week, rows, label):
    questions = {q["id"]: q for q in week["questions"]}
    for row in rows:
        question = questions[row["id"]]
        wanted = set(question["same"])
        place = next((n for n, hit in enumerate(row["hits"], 1) if wanted & set(hit)), 0)
        yield {
            "week": label,
            "key": (label, row["id"]),
            "kind": question["kind"],
            "answerable": bool(question["target"]),
            "place": place,
            "warned": row["warned"],
            "empty": not row["hits"],
            "ms": row["ms"],
        }


def cell(rows, base):
    first = sum(r["place"] == 1 for r in rows)
    five = sum(0 < r["place"] <= 5 for r in rows)
    lost = sum(0 < base[r["key"]] <= 5 and not 0 < r["place"] <= 5 for r in rows)
    return f"{first}/{five}/{lost}"


mode, names, weeks = sys.argv[1], [t["name"] for t in load(sys.argv[2])], sys.argv[3:]
columns = {}
for paths in weeks:
    label, week, trials, *before = paths.split(",")
    week, trials = load(week), load(trials)
    if before:
        columns.setdefault("main", []).extend(judged(week, load(before[0])["mcp"], label))
    for name in names:
        columns.setdefault(name, []).extend(judged(week, trials[name], label))
if mode == "rank":
    base = {r["key"]: r["place"] for r in next(iter(columns.values()))}
    print("first/five/lost " + " ".join(columns))
    sample = [r for r in next(iter(columns.values())) if r["answerable"]]
    for field in ("kind", "week"):
        for value in dict.fromkeys(r[field] for r in sample):
            picked = [[r for r in rows if r["answerable"] and r[field] == value] for rows in columns.values()]
            print(f"{value} n{len(picked[0])} " + " ".join(cell(rows, base) for rows in picked))
    print(f"all n{len(sample)} " + " ".join(cell([r for r in rows if r["answerable"]], base) for rows in columns.values()))
    print("ms " + " ".join(f"{statistics.median(r['ms'] for r in rows):.1f}" for rows in columns.values()))
else:
    kinds = list(dict.fromkeys(r["kind"] for r in next(iter(columns.values())) if not r["answerable"]))
    print("good called weak, then no note for: " + ", ".join(kinds))
    for name, rows in columns.items():
        good = [r for r in rows if 0 < r["place"] <= 5]
        cells = [f"{sum(r['warned'] for r in good)}/{len(good)}"]
        for kind in kinds:
            bad = [r for r in rows if r["kind"] == kind and not r["empty"]]
            cells.append(f"{sum(not r['warned'] for r in bad)}/{len(bad)}")
        print(f"{name} " + " ".join(cells))
