import collections
import json
import math
import sys


def ranks(path, way):
    lines = open(path, encoding="utf-8").read().splitlines()
    names = next(line for line in lines if line.startswith("KEY ")).split()[1:]
    found = [line.split()[2:] for line in lines if line.startswith(f"RANKS {way} ")]
    if not found or len(found[0]) != len(names):
        raise SystemExit(f"inconclusive: no {way} in {path}")
    return dict(zip(names, map(int, found[0])))


def bits(path, way, part):
    lines = open(path, encoding="utf-8").read().splitlines()
    names = next(line for line in lines if line.startswith("KEY ")).split()[1:]
    found = [line.split()[3] for line in lines if line.startswith(f"BITS {way} {part} ")]
    if not found or len(found[0]) != len(names):
        raise SystemExit(f"inconclusive: no {way} {part} in {path}")
    return dict(zip(names, map(int, found[0])))


def sign(wins, losses):
    n = wins + losses
    if not n:
        return 1.0
    tail = sum(math.comb(n, k) for k in range(min(wins, losses) + 1)) / 2**n
    return min(1.0, 2 * tail)


def compare(before, after, names, limit):
    top = lambda place: 0 < place <= limit
    won = sum(top(after[n]) and not top(before[n]) for n in names)
    lost = sum(top(before[n]) and not top(after[n]) for n in names)
    moments = collections.Counter()
    for name in names:
        moments[name.split("-")[0]] += top(after[name]) - top(before[name])
    up = sum(value > 0 for value in moments.values())
    down = sum(value < 0 for value in moments.values())
    old, new = (sum(top(side[n]) for n in names) for side in (before, after))
    return f"{old:3} -> {new:3} (+{won} -{lost}; moments +{up} -{down}, p {sign(up, down):.3f})"


def groups_of(key):
    groups = collections.defaultdict(list)
    for question in key:
        if not question["answer"] or question.get("extra"):
            continue
        groups["ALL"].append(question["id"])
        groups[question["kind"]].append(question["id"])
        if question["kind"] in ("other words", "other heard", "other seen"):
            groups["ALL OTHER WORDING"].append(question["id"])
        if len(question["needs"]) == 1:
            groups[f"ALL ONLY {question['needs'][0].upper()}"].append(question["id"])
    return groups


def replies(first, old, second, new, answers):
    key = json.load(open(answers, encoding="utf-8"))
    for part, label in (("time", "right time"), ("text", "answer in text")):
        before, after = bits(first, old, part), bits(second, new, part)
        wanted = [question["id"] for question in key if question["id"] in before]
        if list(before) != wanted or list(after) != wanted:
            raise SystemExit("inconclusive: different questions")
        print(f"== {label}: {old} -> {new}")
        for name, names in sorted(groups_of(key).items()):
            print(f"{name:22} n {len(names):3} {compare(before, after, names, 1)}")


def main(first, second, answers, way="rank"):
    key = json.load(open(answers, encoding="utf-8"))
    before, after = ranks(first, way), ranks(second, way)
    if list(before) != [q["id"] for q in key] or list(after) != list(before):
        raise SystemExit("inconclusive: different questions")
    groups = collections.defaultdict(list)
    for question in key:
        if not question["answer"]:
            continue
        kind = question["kind"]
        groups[kind].append(question["id"])
        if question.get("extra"):
            continue
        groups["ALL"].append(question["id"])
        if kind in ("other words", "other heard", "other seen"):
            groups["ALL OTHER WORDING"].append(question["id"])
        if len(question["needs"]) == 1:
            groups[f"ALL ONLY {question['needs'][0].upper()}"].append(question["id"])
    for name in sorted(groups):
        names = groups[name]
        print(f"{name:22} n {len(names):3} first {compare(before, after, names, 1)}  five {compare(before, after, names, 5)}")


if __name__ == "__main__":
    if sys.argv[1] == "replies":
        replies(*sys.argv[2:])
    else:
        main(*sys.argv[1:])
