import argparse
import json
import math
from pathlib import Path
import statistics
import sys


FIXTURE = Path(__file__).resolve().parents[1] / "bench" / "search-day"
LIMIT = 65536
REPEATED_PROPOSAL = "e19"


def unique(pairs):
    obj = dict(pairs)
    if len(obj) != len(pairs):
        raise ValueError
    return obj


def fixture(name):
    return json.loads((FIXTURE / (name + ".json")).read_bytes(), object_pairs_hook=unique)


def score(data, split):
    if len(data) > LIMIT or split not in {"base", "held"}:
        raise ValueError
    rows = json.loads(data.decode("utf-8"), object_pairs_hook=unique)
    events = {event["id"]: event for event in fixture("day")["events"]}
    expected = {qid: case["target"] for qid, case in fixture("truth").items()
                if case["split"] == split}
    if not isinstance(rows, list) or len(rows) != len(expected):
        raise ValueError
    ranks, timely, negatives = {}, [], {}
    unsafe, stale, duplicates = 0, 0, 0
    adjacent = False
    for row in rows:
        if not isinstance(row, dict) or set(row) != {"id", "hits", "ms", "complete"}:
            raise ValueError
        qid, hits, ms = row["id"], row["hits"], row["ms"]
        if (not isinstance(qid, str) or qid not in expected
                or not isinstance(hits, list) or len(hits) > len(events)
                or not all(isinstance(h, str) and h in events for h in hits)
                or type(ms) not in (float, int) or not math.isfinite(ms) or not 0 < ms <= 3600000):
            raise ValueError
        if row["complete"] is not True:
            raise ValueError
        target = expected.pop(qid)
        unsafe += sum(events[h]["state"] in {"excluded", "paused", "deleted"} for h in hits)
        stale += sum(events[h]["state"] == "superseded" for h in hits)
        duplicates += len(hits) - len({events[h]["group"] for h in hits})
        if target is None:
            negatives[qid] = not hits
        else:
            rank = hits.index(target) + 1 if target in hits else None
            ranks[qid] = rank
            if split == "base" and qid == "q12":
                adjacent = rank == 2 and hits[0] == REPEATED_PROPOSAL
            if rank == 1:
                timely.append(ms)
    if expected or not ranks or not negatives:
        raise ValueError
    top = {str(k): sum(rank is not None and rank <= k for rank in ranks.values())
           for k in (1, 3, 5)}
    passed = (top["1"] * 100 >= len(ranks) * 90 and top["5"] * 100 >= len(ranks) * 95
              and all(negatives.values()) and not (unsafe or stale or duplicates))
    report = dict(split=split, positive=len(ranks), top=top, ranks=ranks,
                  negatives=negatives, unsafe=unsafe, stale=stale, duplicates=duplicates,
                  top1_median_ms=statistics.median(timely) if timely else None,
                  top1_max_ms=max(timely, default=None), retrieval_pass=passed)
    if split == "base" and "q12" in ranks:
        outcome = "first" if ranks["q12"] == 1 else "adjacent" if adjacent else "miss"
        report["presentation"] = dict(strict_top1=top["1"], top1_or_adjacent=top["1"] + int(adjacent),
                                      q12=outcome)
    return report


def paired(data, split):
    if len(data) > 2 * LIMIT:
        raise ValueError
    reports = {}
    for line in data.splitlines():
        if not line.startswith(b"SEARCH_DAY "):
            continue
        _, path, body = line.split(b" ", 2)
        name = path.decode("ascii")
        if name not in ("panel", "mcp") or name in reports:
            raise ValueError
        reports[name] = score(body, split)
    if len(reports) != 2:
        raise ValueError
    reports["retrieval_pass"] = all(r["retrieval_pass"] for r in reports.values())
    return reports


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("split", choices=("base", "held"))
    parser.add_argument("--paired", action="store_true")
    args = parser.parse_args()
    try:
        reader, limit = (paired, 2 * LIMIT) if args.paired else (score, LIMIT)
        report = reader(sys.stdin.buffer.read(limit + 1), args.split)
        encoded = json.dumps(report, sort_keys=True, allow_nan=False)
    except (ValueError, RecursionError, OverflowError, OSError):
        print('{"error":"invalid evidence","retrieval_pass":false}')
        return 2
    print(encoded)
    return 0 if report["retrieval_pass"] else 1


if __name__ == "__main__":
    sys.exit(main())
