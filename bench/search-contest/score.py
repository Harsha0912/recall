import collections
import datetime
import json
import re
import statistics
import sys

SLACK = 1
STAMP = re.compile(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?Z")


def rows(path):
    with open(path, encoding="utf-8") as file:
        return [json.loads(line) for line in file]


def plain(text):
    return " " + " ".join(re.findall(r"[a-z0-9]+", text.lower().replace("**", ""))) + " "


def inside(question, at):
    return question["from"] - SLACK <= at <= question["to"] + SLACK


def seconds(stamp):
    return datetime.datetime.fromisoformat(stamp.replace("Z", "+00:00")).timestamp()


def ranked(key, found):
    result = {}
    for question, row in zip(key, found):
        if question["id"] != row["id"]:
            raise SystemExit("inconclusive: questions out of order")
        place = next((n for n, hit in enumerate(row["hits"], 1) if inside(question, hit[0])), 0)
        kinds = {hit[1] for hit in row["hits"][:5] if inside(question, hit[0])}
        result[question["id"]] = {
            "rank": place,
            "both": kinds == {0, 1},
            "silent": bool(row["hits"]) and not row["warned"],
        }
    return result


def handed(key, found):
    result = {}
    for question, row in zip(key, found):
        if question["id"] != row["id"]:
            raise SystemExit("inconclusive: questions out of order")
        stamps = [seconds(stamp) for stamp in STAMP.findall(row["reply"])]
        wanted = [question["answer"]] + question["accept"] if question["answer"] else []
        text = plain(row["reply"])
        result[question["id"]] = {
            "time": any(inside(question, at) for at in stamps),
            "text": any(plain(answer) in text for answer in wanted if plain(answer).strip()),
            "bytes": len(row["reply"].encode()),
        }
    return result


def timing(found):
    times = sorted(row["ms"] for row in found[1:])
    middle, slow = statistics.median(times), times[int(len(times) * 0.95)]
    return f"ms first {found[0]['ms']:.0f} middle {middle:.0f} p95 {slow:.0f} worst {times[-1]:.0f}"


def main(answers, *runs):
    key = json.load(open(answers, encoding="utf-8"))
    real = [question for question in key if question["answer"]]
    none = [question for question in key if not question["answer"]]
    for run in runs:
        way, path = run.split("=", 1)
        found = rows(path)
        if len(found) != len(key):
            raise SystemExit("inconclusive: missing questions")
        print("==", way, timing(found))
        if found[0]["hits"] or way.startswith(("rank", "keyword")):
            scores = ranked(key, found)
            for kind in sorted({question["kind"] for question in real}) + ["all"]:
                group = [scores[q["id"]] for q in real if kind in (q["kind"], "all")]
                first = sum(row["rank"] == 1 for row in group)
                five = sum(0 < row["rank"] <= 5 for row in group)
                ten = sum(row["rank"] > 0 for row in group)
                both = sum(row["both"] for row in group)
                print(f"{kind:13} n {len(group):3} first {first:3} five {five:3} ten {ten:3} screen+speech {both:3}")
            silent = sum(scores[q["id"]]["silent"] for q in none)
            print(f"no answer     n {len(none):3} without a warning {silent}")
        else:
            scores = handed(key, found)
            groups = collections.defaultdict(list)
            for question in real:
                groups["+".join(sorted(question["needs"]))].append(scores[question["id"]])
                groups["all"].append(scores[question["id"]])
            for name, group in sorted(groups.items()):
                time = sum(row["time"] for row in group)
                text = sum(row["text"] for row in group)
                size = statistics.median(row["bytes"] for row in group)
                print(f"{name:15} n {len(group):3} right time {time:3} answer in text {text:3} bytes {size:.0f}")


if __name__ == "__main__":
    main(*sys.argv[1:])
