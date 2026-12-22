import collections
import hashlib
import json
import pathlib
import re
import sys

KINDS = {
    "words", "typo", "wrong detail", "other words", "vague",
    "detail", "together", "picture", "changed", "no answer",
}
SOURCES = {"screen", "speech", "picture"}
FIELDS = {
    "id", "area", "app", "title", "url", "screen", "speech", "picture", "lookalikes", "questions",
}


def words(text):
    return set(re.findall(r"[a-z0-9]+", text.lower()))


def problems(moment):
    if set(moment) != FIELDS:
        yield "fields"
        return
    if not 5 <= len(moment["screen"]) <= 12:
        yield "screen lines"
    if any(set(turn) != {"who", "text"} for turn in moment["speech"]):
        yield "speech"
    if len(moment["lookalikes"]) != 3 or any(
        row.get("where") not in ("screen", "speech") or not row.get("text")
        for row in moment["lookalikes"]
    ):
        yield "lookalikes"
    if len(moment["questions"]) != 5:
        yield "question count"
    text = " ".join(moment["screen"] + [moment["title"]] + [t["text"] for t in moment["speech"]])
    for question in moment["questions"]:
        kind, needs = question.get("kind"), set(question.get("needs") or [])
        if kind not in KINDS or not question.get("q") or not needs <= SOURCES:
            yield "question shape"
            continue
        if (kind == "no answer") != (question.get("answer") is None):
            yield "answer and kind disagree"
        if (kind == "no answer") != (not needs):
            yield "needs and kind disagree"
        if kind == "together" and len(needs) < 2:
            yield "together needs one source"
        if kind == "picture" and needs != {"picture"}:
            yield "picture needs"
        if any(not moment[source] for source in needs):
            yield "needs an empty source"
        if kind == "words" and not words(question["q"]) <= words(text):
            yield "words not in moment"


def main(folder):
    data = b""
    moments = []
    for path in sorted(pathlib.Path(folder).glob("part-*.jsonl")):
        raw = path.read_bytes()
        data += raw
        moments += [json.loads(line) for line in raw.decode().splitlines() if line.strip()]
    found = collections.defaultdict(list)
    for moment in moments:
        for problem in problems(moment):
            found[problem].append(moment.get("id"))
    if len({moment["id"] for moment in moments}) != len(moments):
        found["repeated id"].append("set")
    asked = [question for moment in moments for question in moment["questions"]]
    if len({question["q"].lower() for question in asked}) != len(asked):
        found["repeated question"].append("set")
    print("moments", len(moments), "questions", len(asked))
    print("kinds", dict(sorted(collections.Counter(q["kind"] for q in asked).items())))
    print("needs", dict(collections.Counter("+".join(sorted(q["needs"])) for q in asked)))
    print("with speech", sum(bool(m["speech"]) for m in moments), "with picture", sum(bool(m["picture"]) for m in moments))
    for problem, names in found.items():
        print("PROBLEM", problem, len(names), " ".join(map(str, names[:20])))
    print("sha256", hashlib.sha256(data).hexdigest())
    return 1 if found or len(moments) != 72 else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
