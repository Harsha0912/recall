import collections
import datetime
import json
import re
import statistics
import sys

SLACK = 1
CLOSE = 120
STAMP = re.compile(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?Z")


def rows(path):
    with open(path, encoding="utf-8") as file:
        return [json.loads(line) for line in file]


def plain(text):
    return " " + " ".join(re.findall(r"[a-z0-9]+", text.lower().replace("**", ""))) + " "


def inside(question, at):
    return question["from"] - SLACK <= at <= question["to"] + SLACK


def near(question, hit, loose=False):
    if "also" not in question:
        return inside(question, hit[0])
    if len(question["needs"]) == 1 and question["needs"][0] in ("screen", "speech"):
        if hit[1] != (question["needs"][0] == "speech"):
            return False
    spans = question.get("right") or [(question["from"], question["to"])]
    if loose and question["kind"] not in ("with a time", "hard time"):
        spans = spans + [(at, at) for at in question["also"]]
    return any(left - CLOSE <= hit[0] <= right + CLOSE for left, right in spans)


def seconds(stamp):
    return datetime.datetime.fromisoformat(stamp.replace("Z", "+00:00")).timestamp()


def ranked(key, found):
    result = {}
    for question, row in zip(key, found):
        if question["id"] != row["id"]:
            raise SystemExit("inconclusive: questions out of order")
        place = next((n for n, hit in enumerate(row["hits"], 1) if near(question, hit)), 0)
        loose = next((n for n, hit in enumerate(row["hits"], 1) if near(question, hit, True)), 0)
        kinds = {hit[1] for hit in row["hits"][:5] if near(question, hit)}
        result[question["id"]] = {
            "rank": place,
            "loose": loose,
            "both": kinds == {0, 1},
            "warned": row["warned"],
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
            "time": any(near(question, (at, question["needs"] == ["speech"])) for at in stamps),
            "text": any(plain(answer) in text for answer in wanted if plain(answer).strip()),
            "bytes": len(row["reply"].encode()),
        }
    return result


RANKED = {"bare", "neighbours", "apart", "reworded", "turns", "short", "ordinary", "spoken", "written", "people", "apps", "rank", "fair", "keyword", "deep", "heard", "heardwords", "heardmeaning", "seenwords", "seenmeaning"}


def labels(key, found):
    tally = collections.Counter()
    for question, row in zip(key, found):
        if question["id"] != row["id"]:
            raise SystemExit("inconclusive: questions out of order")
        shown = row["hits"][:5]
        for hit in shown:
            sort = "no answer" if not question["answer"] else "right" if inside(question, hit[0]) else "wrong"
            tally[sort, "shown"] += 1
            tally[sort, "meaning only"] += not hit[2]
            tally[sort, "meaning only, but every word is there"] += not hit[2] and bool(hit[3])
        sort = "questions with an answer" if question["answer"] else "questions without"
        tally[sort, "all"] += 1
        tally[sort, "first is meaning only"] += bool(shown) and not shown[0][2]
        tally[sort, "whole top five is meaning only"] += bool(shown) and not any(hit[2] for hit in shown)
    for (sort, name), count in tally.items():
        print("LABEL", sort, "|", name, count)


def counts(name, group):
    first = sum(row["rank"] == 1 for row in group)
    five = sum(0 < row["rank"] <= 5 for row in group)
    ten = sum(0 < row["rank"] <= 10 for row in group)
    found = sum(row["rank"] > 0 for row in group)
    both = sum(row["both"] for row in group)
    print(f"{name:28} n {len(group):3} first {first:3} five {five:3} ten {ten:3} any {found:3} both {both:3}")


def timing(found):
    times = sorted(row["ms"] for row in found[1:])
    middle, slow = statistics.median(times), times[int(len(times) * 0.95)]
    return f"ms first {found[0]['ms']:.0f} middle {middle:.0f} p95 {slow:.0f} worst {times[-1]:.0f}"


def main(answers, *runs):
    key = json.load(open(answers, encoding="utf-8"))
    real = [question for question in key if question["answer"]]
    none = [question for question in key if not question["answer"]]
    print("KEY", " ".join(q["id"] for q in key))
    for run in runs:
        way, path = run.split("=", 1)
        found = rows(path)
        if len(found) != len(key):
            raise SystemExit("inconclusive: missing questions")
        print("==", way, timing(found))
        if way == "trace":
            for question, row in zip(key, found):
                parts = [f"{int(place)},{mine:.3f},{best:.3f}" for place, mine, best in row["hits"]]
                print("T", question["id"], " ".join(parts))
            continue
        if way == "label":
            labels(key, found)
            continue
        if way in RANKED:
            scores = ranked(key, found)
            for kind in sorted({question["kind"] for question in real}) + ["all"]:
                group = [q for q in real if q["kind"] == kind or kind == "all" and not q.get("extra")]
                counts(kind, [scores[q["id"]] for q in group])
                for need in ("screen", "speech"):
                    only = [scores[q["id"]] for q in group if q["needs"] == [need]]
                    if only and len(only) < len(group):
                        counts(f"  {kind}, {need} only", only)
            print("RANKS", way, " ".join(str(scores[q["id"]]["rank"]) for q in key))
            alone = [(q, row) for q, row in zip(key, found) if "fresh" in q and q["needs"] == ["screen"]]
            if alone:
                first = collections.Counter()
                for q, row in alone:
                    hit = row["hits"][0] if row["hits"] else None
                    sort = "nothing" if not hit else "right" if near(q, hit) else "spoken line" if hit[1] else "older page about it" if near(q, hit, True) else "page that only mentions it"
                    first[q["kind"], sort] += 1
                for (fresh, sort), count in sorted(first.items()):
                    print("ONE WORD", fresh, "| first is", sort, count)
            old = [q for q in real if "now" not in q and any("also" in r for r in key)]
            newest = max(q["to"] for q in key)
            for name, group in (("a week or less", [q for q in old if newest - q["to"] <= 7 * 86_400]), ("older", [q for q in old if newest - q["to"] > 7 * 86_400])):
                kept = [q for q in group if q["kind"] in ("asked seen", "asked heard", "vague", "wrong detail")]
                if kept:
                    counts(f"half-remembered, {name}", [scores[q["id"]] for q in kept])
            if any("also" in q for q in key):
                print("LOOSE", way, " ".join(str(scores[q["id"]]["loose"]) for q in key))
            good = [scores[q["id"]] for q in real if not q.get("extra") and 0 < scores[q["id"]]["rank"] <= 5]
            print(f"good answers in the top five, marked weak {sum(row['warned'] for row in good)} of {len(good)}")
            silent = sum(scores[q["id"]]["silent"] for q in none)
            print(f"no answer     n {len(none):3} without a warning {silent}")
        else:
            scores = handed(key, found)
            for part in ("time", "text"):
                bits = "".join("1" if scores[q["id"]][part] else "0" for q in key)
                print("BITS", way, part, bits)
            groups = collections.defaultdict(list)
            for question in real:
                if question.get("extra"):
                    groups[question["kind"]].append(scores[question["id"]])
                    continue
                groups["+".join(sorted(question["needs"]))].append(scores[question["id"]])
                groups["all"].append(scores[question["id"]])
            for name, group in sorted(groups.items()):
                time = sum(row["time"] for row in group)
                text = sum(row["text"] for row in group)
                size = statistics.median(row["bytes"] for row in group)
                print(f"{name:20} n {len(group):3} right time {time:3} answer in text {text:3} bytes {size:.0f}")


if __name__ == "__main__":
    main(*sys.argv[1:])
