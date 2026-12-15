"""Score synthetic words only. No recognition, PCM or hardware verification.

Pipe one JSON object with included and allowed keys, each containing mic and
system transcript strings. Both system references are control. Trial order
does not matter. Use ASCII words with spaces or punctuation, at most 128
words per transcript and 8192 bytes total. Each route needs at least 95% ordered hits
and zero insertions. Exit 0 for clean, 1 for a failed
score, 2 for invalid evidence. Insertions count all unmatched observations,
including excess reference repeats, wrong-route words and excluded canaries.
"""

from collections import Counter
import json
from pathlib import Path
import re
import runpy
import sys


LIMIT = 8192
TRIALS = ("included", "allowed")
ROUTES = ("mic", "system")
PHRASES = runpy.run_path(str(Path(__file__).resolve().parents[1] / "bench/voice_fixtures.py"))["PHRASES"]


def words(text):
    if not isinstance(text, str) or not re.fullmatch(r"[A-Za-z\s.,!?:;'\-]+", text, re.ASCII):
        raise ValueError
    tokens = re.findall("[a-z]+", text.lower())
    if not 1 <= len(tokens) <= 128:
        raise ValueError
    return tokens


def unique(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError
    return result


def ordered_hits(reference, observed):
    previous = [0] * (len(reference) + 1)
    for token in observed:
        row = [0]
        for i, expected in enumerate(reference):
            row.append(previous[i] + 1 if token == expected else max(row[-1], previous[i + 1]))
        previous = row
    return previous[-1]


def measure(reference, observed, foreign, excluded):
    hits = ordered_hits(reference, observed)
    extra = Counter(observed) - Counter(reference)
    return dict(expected=len(reference), hits=hits, misses=len(reference) - hits,
                insertions=len(observed) - hits, repeats=sum(extra[w] for w in set(reference)),
                wrong_route=sum(w in foreign for w in observed),
                excluded=sum(w in excluded for w in observed))


def score(data):
    if len(data) > LIMIT:
        raise ValueError
    trials = json.loads(data.decode("utf-8"), object_pairs_hook=unique)
    if not isinstance(trials, dict) or trials.keys() != set(TRIALS):
        raise ValueError
    refs = {key: words(PHRASES[key]) for key in (*TRIALS, "control", "private", "off")}
    if any(len(seq) != 8 or seq[:4] != seq[4:] for seq in refs.values()):
        raise ValueError
    if len(set().union(*refs.values())) != 20:
        raise ValueError
    foreign = {"mic": set(refs["control"]), "system": set(refs["included"] + refs["allowed"])}
    excluded = set(refs["private"] + refs["off"])
    counts = {}
    for trial, pair in trials.items():
        if not isinstance(pair, dict) or pair.keys() != set(ROUTES):
            raise ValueError
        counts[trial] = {
            route: measure(refs[trial if route == "mic" else "control"],
                           words(pair[route]), foreign[route], excluded)
            for route in ROUTES
        }
    totals = {}
    for route in ROUTES:
        total = Counter()
        for trial in TRIALS:
            total.update(counts[trial][route])
        total["pass"] = (100 * total["hits"] >= 95 * total["expected"]
                         and not total["insertions"] and not total["wrong_route"] and not total["excluded"])
        totals[route] = total
    return {"protocol": "synthetic-paired-words", "trials": counts, "routes": totals,
            "pass": all(row["pass"] for row in totals.values())}


def main():
    try:
        if len(sys.argv) != 1:
            raise ValueError
        report = score(sys.stdin.buffer.read(LIMIT + 1))
    except (ValueError, RecursionError, OSError):
        print('{"pass":false,"error":"invalid evidence"}')
        return 2
    print(json.dumps(report, sort_keys=True))
    return 0 if report["pass"] else 1


if __name__ == "__main__":
    sys.exit(main())
