import collections
import json
import sys

from score import near


def read(path):
    return [json.loads(line)["hits"] for line in open(path, encoding="utf-8")]


def main(name, first, second, answers):
    key = json.load(open(answers, encoding="utf-8"))
    tally = collections.defaultdict(collections.Counter)
    for question, old, new in zip(key, read(first), read(second)):
        count = tally[question["kind"]]
        count["questions"] += 1
        right = [bool(hits) and near(question, hits[0]) for hits in (old, new)]
        count["first before"] += right[0]
        count["first after"] += right[1]
        if not right[0] or right[1]:
            continue
        count["lost first"] += 1
        page = next((hit for hit in new if near(question, hit)), None)
        top = new[0]
        was = next((hit for hit in old if hit[:2] == top[:2]), None)
        sort = "spoken line" if top[1] else "other screen"
        tie = page is not None and page[2] == top[2]
        count["lost to a " + sort] += 1
        count["lost to a " + sort + ", exact tie"] += tie
        count["winner is newer"] += page is not None and top[0] > page[0]
        print("LOST", name, question["id"], repr(question["q"]), "to", sort, "tie" if tie else "no tie",
              "page", page and round(page[2], 5), "winner", round(top[2], 5), "winner before", was and round(was[2], 5),
              "newer by hours", page and round((top[0] - page[0]) / 3600, 1), "page now at", new.index(page) + 1 if page else 0)
    for kind, count in sorted(tally.items()):
        print("TIES", name, kind, dict(count))


if __name__ == "__main__":
    main(*sys.argv[1:])
