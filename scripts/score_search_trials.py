import json
import statistics
import sys


def load(path):
    with open(path, encoding="utf-8") as file:
        return json.load(file)


def ranks(week, rows):
    wanted = {q["id"]: set(q["same"]) for q in week["questions"]}
    return {
        row["id"]: next((n for n, hit in enumerate(row["hits"], 1) if wanted[row["id"]] & set(hit)), 0)
        for row in rows
    }


def ranking(week, trials, before):
    columns = {"main": before["mcp"], **trials} if before else trials
    found = {name: ranks(week, rows) for name, rows in columns.items()}
    base = found[next(iter(found))]
    questions = [q for q in week["questions"] if q["target"]]
    kinds = list(dict.fromkeys(q["kind"] for q in questions))
    print("first/five/lost from five | " + " | ".join(columns))
    for kind in kinds + ["all"]:
        ids = [q["id"] for q in questions if kind in (q["kind"], "all")]
        cells = []
        for places in found.values():
            first = sum(places[i] == 1 for i in ids)
            five = sum(0 < places[i] <= 5 for i in ids)
            lost = sum(0 < base[i] <= 5 and not 0 < places[i] <= 5 for i in ids)
            cells.append(f"{first}/{five}/{lost}")
        print(f"{kind} n{len(ids)} | " + " | ".join(cells))
    print("ms | " + " | ".join(f"{statistics.median(r['ms'] for r in rows):.1f}" for rows in columns.values()))


def warnings(week, trials):
    questions = {q["id"]: q for q in week["questions"]}
    for name, rows in trials.items():
        places = ranks(week, rows)
        good = [r for r in rows if 0 < places[r["id"]] <= 5]
        cells = [f"good called weak {sum(r['warned'] for r in good)}/{len(good)}"]
        for kind in dict.fromkeys(q["kind"] for q in questions.values() if not q["target"]):
            bad = [r for r in rows if questions[r["id"]]["kind"] == kind and r["hits"]]
            cells.append(f"{kind} no note {sum(not r['warned'] for r in bad)}/{len(bad)}")
        print(f"{name} | " + " | ".join(cells))


mode, week, trials = sys.argv[1], load(sys.argv[2]), load(sys.argv[3])
if mode == "rank":
    order = [t["name"] for t in load(sys.argv[4])]
    ranking(week, {n: trials[n] for n in order}, load(sys.argv[5]) if len(sys.argv) > 5 else None)
else:
    warnings(week, {t["name"]: trials[t["name"]] for t in load(sys.argv[4])})
