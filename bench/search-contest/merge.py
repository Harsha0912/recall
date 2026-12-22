import json
import sys

from score import near


def fused(lists, first=1.0):
    scores = {}
    for number, hits in enumerate(lists):
        for place, hit in enumerate(hits):
            scores[hit] = scores.get(hit, 0) + (first if number == 0 else 1) / (11 + place)
    return sorted(scores, key=lambda hit: -scores[hit])


def turns(lists):
    kept = []
    for place in range(max(map(len, lists), default=0)):
        for hits in lists:
            if place < len(hits) and hits[place] not in kept:
                kept.append(hits[place])
    return kept


def topped(lists):
    rest = fused(lists[1:])
    return lists[0][:1] + [hit for hit in rest if hit not in lists[0][:1]]


WAYS = {"fused": fused, "double": lambda lists: fused(lists, 2.0), "turns": turns, "topped": topped}


def main(result, answers, *sets):
    key = json.load(open(answers, encoding="utf-8"))
    rows = [json.loads(line) for line in open(result, encoding="utf-8")]
    assert [row["id"] for row in rows] == [question["id"] for question in key]
    print("KEY", " ".join(question["id"] for question in key))
    lists = [[[tuple(hit[:2]) for hit in row["hits"] if hit[2] == n] for n in range(1 + 4 * len(sets))] for row in rows]

    def show(name, merged):
        places = [next((n for n, hit in enumerate(hits[:10], 1) if near(question, hit)), 0) for question, hits in zip(key, merged)]
        print("RANKS", name, " ".join(map(str, places)))

    show("apps", [row[0] for row in lists])
    for number, name in enumerate(sets):
        start = 1 + 4 * number
        for more in range(4):
            show(f"{name}-alone-{more + 1}", [row[start + more] for row in lists])
        for more in (1, 2, 4):
            for way, merge in WAYS.items():
                show(f"{name}-{way}-{more + 1}", [merge([row[0]] + row[start : start + more]) for row in lists])


if __name__ == "__main__":
    main(*sys.argv[1:])
