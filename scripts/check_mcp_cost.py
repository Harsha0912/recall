import json
import sys


SIZES = (8, 128, 2048)
MODES = ("none", "json", "findings")
TASKS = {"Atlas", "Beacon", "Cedar", "Delta", "Elm"}


def check(records):
    expected = {(size, mode) for size in SIZES for mode in MODES}
    summaries = {(r["rows"], r["mode"]): r for r in records}
    if set(summaries) != expected or len(records) != len(expected):
        raise ValueError("Expected one control, history and findings summary per size")
    failures, notices = [], []
    for (size, mode), row in sorted(summaries.items()):
        label = f"{size} {mode}"
        if set(row["tasks"]) != TASKS:
            raise ValueError(f"{label} requires all five tasks")
        scores = [row, *row["tasks"].values()]
        for key in ("correct", "evidence", "success"):
            passed = {task for task, score in row["tasks"].items() if score[key] is True}
            if passed != ({"Elm"} if mode == "none" else TASKS) or row[key] != len(passed):
                failures.append(f"{label} {key} coverage")
        if row["tasks"]["Elm"]["hits"] or any(score["duplicates"] for score in scores):
            failures.append(f"{label} false match or duplicate")
        if mode == "none":
            zero = dict(low=0, median=0, p95=0, high=0)
            if any(row[key] != zero for key in ("incremental", "search_call", "result")):
                failures.append(f"{label} unexpected Recall tokens")
            if any(row[key] != 0 for key in ("schema", "instructions", "briefing", "briefing_call", "retries")):
                failures.append(f"{label} unexpected setup or retries")
            if any(score["hits"] != 0 for score in scores):
                failures.append(f"{label} unexpected hits")
            continue
        if row["duplicate_rate"] != 0:
            failures.append(f"{label} duplicate rate")
        if not 0 < row["incremental"]["p95"] < 5000:
            failures.append(f"{label} session budget")
        if not row["schema"] > 0:
            failures.append(f"{label} missing schema tokens")
        elif row["schema"] >= 1500:
            target = notices if mode == "json" else failures
            target.append(f"{label} schema {row['schema']} exceeds target <1500")
        if not 0 <= row["briefing"] <= 250:
            failures.append(f"{label} briefing budget")
        if mode == "findings":
            for key in ("replayed", "stale", "out_of_scope"):
                if any(score[key] for score in scores):
                    failures.append(f"{label} {key}")
            if not row["evidence_calls"] >= 5:
                failures.append(f"{label} missing evidence calls")
            if not 0 < row["preview"]["p95"] <= row["preview"]["high"] <= 500:
                failures.append(f"{label} preview budget")
            if not 0 < row["contribution"]["median"] <= 100:
                failures.append(f"{label} contribution budget")
    if failures:
        raise ValueError(", ".join(failures))
    return notices


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit("Usage: check_mcp_cost.py history.jsonl findings.jsonl")
    try:
        records = []
        for path in sys.argv[1:]:
            with open(path, encoding="utf-8") as stream:
                records.extend(json.loads(line) for line in stream)
        notices = check(records)
    except (KeyError, OSError, TypeError, ValueError) as error:
        sys.exit(f"MCP comparison failed: {error}")
    for notice in notices:
        print("Open target:", notice)
    for size in SIZES:
        values = {r["mode"]: r["incremental"]["p95"] for r in records if r["rows"] == size}
        print(f"{size} events, incremental p95 tokens, history {values['json']}, findings {values['findings']}")
