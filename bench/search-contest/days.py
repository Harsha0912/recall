import collections
import json
import sys

from score import near

DAY = 86_400
HALF = ("asked seen", "asked heard", "vague", "wrong detail")


def capped(rows, mark, most, first=10):
    count, front, back = collections.Counter(), [], []
    for row in rows:
        name = mark(row)
        if len(front) < first and count[name] < most:
            count[name] += 1
            front.append(row)
        else:
            back.append(row)
    return front + back


def day(row):
    return int(row[0] // DAY)


def page(row):
    return row[4] if row[1] == 0 else ("said", row[0])


def fair(pool, margin):
    pool = sorted(pool, key=lambda row: -row[3])
    if not pool:
        return []
    close = [row for row in pool if row[3] >= pool[0][3] - margin]
    turn, order = collections.Counter(), []
    for row in close:
        order.append((turn[day(row)], -row[3], row))
        turn[day(row)] += 1
    order.sort(key=lambda entry: entry[:2])
    kept = {tuple(row) for row in close}
    return [entry[2] for entry in order] + [row for row in pool if tuple(row) not in kept]


def one_page(rows):
    return capped(rows, page, 1, len(rows))


def main(result, answers):
    key = json.load(open(answers, encoding="utf-8"))
    rows = [json.loads(line) for line in open(result, encoding="utf-8")]
    assert [row["id"] for row in rows] == [question["id"] for question in key]
    print("KEY", " ".join(question["id"] for question in key))
    lists = [[[hit for hit in row["hits"] if hit[2] == n] for n in range(3)] for row in rows]

    def place(question, hits, most=50):
        return next((n for n, hit in enumerate(hits[:most], 1) if near(question, hit)), 0)

    tally = collections.defaultdict(collections.Counter)
    for question, (now, right, pool) in zip(key, lists):
        if not question["answer"]:
            continue
        kind = question["kind"]
        names = [kind] + (["HALF REMEMBERED"] if kind in HALF else []) + (["OTHER WORDING"] if kind.startswith("other") else [])
        names += [] if question.get("extra") else ["ALL WRITTEN"]
        at = place(question, now)
        pages = {page(hit) for hit in now[:50] if hit[1] == 0}
        mine = {page(hit) for hit in right + pool if near(question, hit) and hit[1] == 0}
        for name in names:
            count = tally[name]
            count["n"] += 1
            count["top 5"] += 0 < at <= 5
            count["6 to 50"] += at > 5
            if at:
                continue
            count["not in 50"] += 1
            count["in 100"] += place(question, now, 100) > 0
            count["right day finds it"] += place(question, right) > 0
            count["same page at another time"] += bool(mine & pages)
            count["in the pool of each day"] += place(question, pool, len(pool)) > 0
    for name, count in sorted(tally.items()):
        print("MISS", name, dict(count))

    ways = {"now": lambda now, pool: now}
    for most in (1, 2, 3):
        ways[f"day{most}"] = lambda now, pool, most=most: capped(now, day, most)
    for most in (1, 2):
        ways[f"page{most}"] = lambda now, pool, most=most: capped(now, page, most)
    ways["deep"] = lambda now, pool: sorted(pool, key=lambda row: -row[3])
    ways["deeppage"] = lambda now, pool: one_page(sorted(pool, key=lambda row: -row[3]))
    for margin in (0.02, 0.05, 0.1):
        ways[f"fair{margin}"] = lambda now, pool, margin=margin: fair(pool, margin)
        ways[f"fairpage{margin}"] = lambda now, pool, margin=margin: fair(one_page(sorted(pool, key=lambda row: -row[3])), margin)
    for name, way in ways.items():
        for guard in (False, True):
            if guard and name[0:4] not in ("deep", "fair"):
                continue
            places = []
            for question, (now, right, pool) in zip(key, lists):
                keep = guard and any(hit[5] for hit in now)
                places.append(place(question, now if keep else way(now, pool), 10))
            print("RANKS", name + ("+words" if guard else ""), " ".join(map(str, places)))


if __name__ == "__main__":
    main(*sys.argv[1:])
