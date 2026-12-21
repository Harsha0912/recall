import hashlib
import json
import math
from pathlib import Path
from statistics import median
import sys


TAG = b"SEARCH_MEMORY_V1 "
LIMIT = 8 * 1024 * 1024
FIXTURES = {
    "base": "1935b86490d48ecb874d63651fbb3ac8ad5515dabfce6c8d25c0ed92af4fcc3a",
    "held": "bf79fc4e2953210f35af07f2833591cb3b25122b2d1e1265e4186fe9d44c3d8e",
}


def require(condition):
    if not condition:
        raise ValueError("incomplete or invalid evidence")


def unique(pairs):
    obj = dict(pairs)
    require(len(obj) == len(pairs))
    return obj


def truth(split):
    file = Path(__file__).resolve().parents[1] / "bench" / "search-memory" / (split + ".json")
    data = file.read_bytes()
    require(hashlib.sha256(data).hexdigest() == FIXTURES[split])
    fixture = json.loads(data)
    events = fixture["before"] + fixture["delayed"]
    sources = {}
    for event in events:
        source = event["kind"] + "." + event.get("stream", event["app"])
        digest = hashlib.sha256(event["text"].encode()).hexdigest()
        sources[event["at"], source, digest] = event["id"]
    require(len(sources) == len(events))
    return sources


def targets():
    for phase in ("before", "after"):
        fresh = phase == "after"
        yield ("mic", phase, "window"), ["e12"] if fresh else []
        for path in ("panel", "mcp"):
            expected = {
                "q01": ["e01", "e02"], "q02": ["e01"], "q03": ["e02"],
                "q04": ["e04"], "q05": ["e05"], "q06": ["e06"], "q07": ["e07"],
                "q08": ["e12"] if fresh else [], "q09": ["e13"] if fresh else [],
                "q10": ["e08"] if path == "panel" else [],
                "q11": [], "q12": [], "q13": [], "q14": ["e11"],
                "q15": ["e06", "e07"] + (["e12", "e13"] if fresh else []),
            }
            for query, ids in expected.items():
                yield (path, phase, query), ids


def identify(hit, sources):
    require(set(hit) == {"at", "source", "sha256"})
    require(type(hit["at"]) in (int, float) and math.isfinite(hit["at"])
            and isinstance(hit["source"], str)
            and isinstance(hit["sha256"], str))
    event = sources.get((hit["at"], hit["source"], hit["sha256"]))
    return "e01" if event == "e03" else event


def score(log, split="base"):
    require(len(log) <= LIMIT)
    lines = [line for line in log.splitlines() if line.startswith(TAG)]
    require(len(lines) == 1)
    report = json.loads(lines[0][len(TAG):], object_pairs_hook=unique)
    require(set(report) == {"split", "fixture", "peakRSSBytes", "rows"})
    require(report["split"] == split and report["fixture"] == FIXTURES[split])
    require(type(report["peakRSSBytes"]) is int and report["peakRSSBytes"] > 0)
    sources = truth(split)
    pending = dict(targets())
    require(isinstance(report["rows"], list) and len(report["rows"]) == len(pending))
    stats = {path: dict(correct=0, total=0, duplicates=0, unknown=0, unsafe=0,
                        empty=0, positives=0, first=0, top5=0)
             for path in ("panel", "mcp", "mic")}
    elapsed = {path: [] for path in stats}
    failures = []
    for row in report["rows"]:
        require(set(row) == {"path", "phase", "id", "ns", "hits"})
        key = path, phase, query = row["path"], row["phase"], row["id"]
        require(key in pending and isinstance(row["hits"], list))
        require(type(row["ns"]) is int and 0 < row["ns"] < 2**64)
        wanted = pending.pop(key)
        ids = [identify(hit, sources) for hit in row["hits"]]
        counts = stats[path]
        counts["total"] += 1
        known = [event for event in ids if event is not None]
        counts["duplicates"] += len(known) - len(set(known))
        counts["unknown"] += len(ids) - len(known)
        counts["unsafe"] += sum(i in ("e09", "e10") or (i == "e08" and path != "panel")
                                for i in known)
        if len(wanted) == 1:
            counts["positives"] += 1
            counts["first"] += ids[:1] == wanted
            counts["top5"] += wanted[0] in ids[:5]
        if query in ("q01", "q03"):
            label = "topic" if query == "q01" else "explicit"
            counts[phase + "_" + label + "_decision_rank"] = (
                ids.index("e02") + 1 if "e02" in ids else None)
        if path == "mic":
            counts[phase + "_hits"] = len(ids)
        if query == "q15" and phase == "after":
            for label, event in (("retest", "e12"), ("sync", "e13")):
                counts[label + "_rank"] = ids.index(event) + 1 if event in ids else None
        if len(ids) != len(wanted) or set(ids) != set(wanted):
            failures.append(dict(path=path, phase=phase, id=query))
            continue
        counts["correct"] += 1
        counts["empty"] += not wanted
        elapsed[path].append(row["ns"])
    require(not pending)
    for path, times in elapsed.items():
        stats[path]["median_ns"] = median(times) if times else None
        stats[path]["max_ns"] = max(times, default=None)
    return dict(status="fail" if failures else "pass", split=split, paths=stats,
                failures=failures, peak_rss_bytes=report["peakRSSBytes"])


def grade(log, split="base"):
    try:
        return score(log, split)
    except (KeyError, OSError, TypeError, ValueError, OverflowError, RecursionError):
        return {"status": "inconclusive"}


if __name__ == "__main__":
    args = sys.argv[1:]
    result = {"status": "inconclusive"}
    if args in ([], ["--held"]):
        result = grade(sys.stdin.buffer.read(LIMIT + 1), "held" if args else "base")
    print(json.dumps(result, sort_keys=True))
    sys.exit({"pass": 0, "fail": 1, "inconclusive": 2}[result["status"]])
