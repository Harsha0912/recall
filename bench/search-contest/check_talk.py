import collections
import json
import pathlib
import statistics
import sys

NEEDS = {"asked heard": "speech", "asked seen": "screen", "other heard": "speech", "other seen": "screen"}


def read(folder, pattern):
    return [
        json.loads(line)
        for path in sorted(pathlib.Path(folder).glob(pattern))
        for line in path.read_text().splitlines()
        if line.strip()
    ]


def main(moments, talks):
    old = {row["id"]: row for row in read(moments, "part-*.jsonl") if row["speech"]}
    new = read(talks, "talk-*.jsonl")
    found, words = collections.defaultdict(list), []
    if sorted(row["id"] for row in new) != sorted(old):
        found["wrong moments"].append(len(new))
    for row in new:
        size = sum(len(turn["text"].split()) for turn in row["speech"])
        words.append(size)
        if not 130 <= size <= 300:
            found["length"].append(row["id"])
        if {turn["who"] for turn in old.get(row["id"], row)["speech"]} - {turn["who"] for turn in row["speech"]}:
            found["missing speaker"].append(row["id"])
        if sorted(q["kind"] for q in row["questions"]) != sorted(NEEDS):
            found["kinds"].append(row["id"])
        elif any(q["needs"] != [NEEDS[q["kind"]]] or not q["answer"] for q in row["questions"]):
            found["needs or answer"].append(row["id"])
    print("talks", len(new), "of", len(old), "words median", statistics.median(words) if words else 0)
    for problem, names in found.items():
        print("PROBLEM", problem, len(names), " ".join(map(str, names[:20])))
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
