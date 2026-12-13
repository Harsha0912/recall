import json
import sys
from datetime import datetime, timedelta, timezone

from mcp_context_cost import TASKS, distribution, grade, text, tokens


MARKER = "MCP_DEFAULT_SAMPLE "
QUALITY = tuple(TASKS)
STRESS = ("Common", "Escaping", "Twins")
GROUPS = {8: QUALITY, 128: QUALITY, 2048: QUALITY, 2048 + 24 + 1 + 2: STRESS}
ROUNDS = 5
BUDGET = 500
WARNING = "Keyword search only. Meaning search is off."
HINT = "Preview. Set limit=20 for full results."


def fixture(rows, query):
    seed = [
        "Atlas handoff. Next step is to rotate logs.",
        "Atlas handoff. Next step is to rotate logs.",
        "Beacon rollout is Monday.",
        "Beacon correction. Rollout is Friday.",
        "Cedar proposal. Color is blue.",
        "Cedar proposal. Color is red.",
        "Delta decision. Region is north.",
        "Delta lunch order.",
    ]
    if query in QUALITY:
        for i, snippet in enumerate(seed):
            if query in snippet:
                yield i, f"Note {i}", snippet
        if query == "Delta":
            for i in range(16, rows, 16):
                yield -i, f"Note {i}", f"Delta lunch order number {i}."
    elif query == "Common":
        for i in range(24):
            body = " ".join(f"field{i}x{j}" for j in range(19))
            yield i, f"Report {i}", f"Common entry {i}. {body}"
    elif query == "Escaping":
        escaped = '"\\\t雪' * 48
        yield 24, "Quoted\n" + escaped, "Escaping " + escaped + " end"
    elif query == "Twins":
        yield 25, "Shared title", "Twins approved the green proposal."
        yield 26, "Shared title", "Twins rejected the orange proposal."


def check_control(rows, query, hits):
    start = datetime(2025, 1, 1 if query in QUALITY else 2, tzinfo=timezone.utc)
    expected = {
        (start + timedelta(minutes=i)).strftime("%Y-%m-%dT%H:%M:%SZ"): (title, snippet)
        for i, title, snippet in fixture(rows, query)
    }
    count = 1 if query == "Atlas" else min(20, len(expected))
    if len(hits) != count or len({hit["startedAt"] for hit in hits}) != count:
        raise ValueError(f"{rows} {query}: missing or repeated control hit")
    for hit in hits:
        source = expected.get(hit["startedAt"])
        if source is None or hit != dict(
            kind="screen", app="Notebook", startedAt=hit["startedAt"],
            windowTitle=source[0], snippet=source[1],
        ):
            raise ValueError(f"{rows} {query}: fabricated or mismatched control hit")
    if query in QUALITY and not grade(query, hits)["success"]:
        raise ValueError(f"{rows} {query}: control lost expected evidence")


def check_preview(query, preview, control):
    shown, full = preview["results"], control["results"]
    if preview == control:
        return
    if preview["note"] != WARNING + " " + HINT or not 0 < len(shown) <= len(full):
        raise ValueError(f"{query}: missing preview or full retrieval route")
    if shown == full[:len(shown)] and len(shown) < len(full):
        return
    if query == "Escaping" and len(shown) == 1:
        visible = shown[0]["snippet"]
        expected = dict(full[0])
        del expected["windowTitle"]
        if (visible.endswith("…") and visible.startswith('Escaping "\\\t雪')
                and full[0]["snippet"].startswith(visible[:-1])
                and shown[0] == dict(expected, snippet=visible)):
            return
    raise ValueError(f"{query}: preview is not a faithful ranked prefix")


def read_call(call, query, replay):
    args = {"q": query}
    if replay:
        args["limit"] = 20
    if call["method"] != "tools/call" or call["params"] != {"name": "search", "arguments": args}:
        raise ValueError(f"{query}: unexpected request")
    if call["result"].get("isError") or call["result"]["content"][0]["type"] != "text":
        raise ValueError(f"{query}: invalid tool reply")
    raw = text(call)
    reply = json.loads(raw)
    if (set(reply) != {"mode", "note", "results"} or reply["mode"] != "keyword"
            or not isinstance(reply["results"], list) or (replay and reply["note"] != WARNING)):
        raise ValueError(f"{query}: invalid JSON search or fallback")
    if type(call["nanos"]) is not int or call["nanos"] <= 0:
        raise ValueError(f"{query}: invalid duration")
    cost_in, cost_out = tokens(call["params"]), tokens(raw)
    return reply, dict(input=cost_in, output=cost_out, total=cost_in + cost_out,
                       search_ms=call["nanos"] / 1e6, hits=len(reply["results"]))


def metrics(samples):
    return {key: distribution([sample[key] for sample in samples]) for key in samples[0]}


def summarize(rows, calls):
    queries = GROUPS[rows]
    if len(calls) != 2 * ROUNDS * len(queries):
        raise ValueError(f"{rows}: expected paired defaults and limit=20 replays")
    quality = queries == QUALITY
    scores, prior = {}, {}
    defaults, controls = [], []
    for query, first, second in zip(queries * ROUNDS, calls[::2], calls[1::2]):
        preview, measured = read_call(first, query, False)
        control, replay = read_call(second, query, True)
        check_control(rows, query, control["results"])
        check_preview(query, preview, control)
        if prior.setdefault(query, (preview, control)) != (preview, control):
            raise ValueError(f"{rows}: unstable results for {query}")
        hits = preview["results"]
        if quality:
            scores[query] = grade(query, hits)
        else:
            snippets = [hit["snippet"].replace("**", "").strip().lower() for hit in hits]
            scores[query] = dict(
                success=query != "Twins" or len(hits) == 2,
                hits=len(hits), duplicates=len(hits) - len(set(snippets)),
            )
        defaults.append(measured)
        controls.append(replay)

    flags = []
    for index, query in enumerate(queries):
        task = scores[query]
        task["default"] = metrics(defaults[index::len(queries)])
        task["limit20"] = metrics(controls[index::len(queries)])
        if not task["success"]:
            flags.append(f"{query} {'retrieval' if quality else 'stress fixture'}")
        if task["default"]["total"]["high"] > BUDGET:
            flags.append(f"{query} input plus output exceeds {BUDGET}")
    hits = sum(task["hits"] for task in scores.values())
    duplicates = sum(task["duplicates"] for task in scores.values())
    if not hits or duplicates / hits >= .05:
        flags.append("duplicate rate")
    return dict(
        rows=rows, group="quality" if quality else "stress", mode="default-json",
        rounds=ROUNDS, calls=len(defaults), default=metrics(defaults), limit20=metrics(controls),
        within_budget=sum(sample["total"] <= BUDGET for sample in defaults),
        success=sum(task["success"] for task in scores.values()), cases=len(scores),
        hits=hits, duplicates=duplicates, duplicate_rate=duplicates / hits if hits else None,
        tasks=scores, flags=flags,
    )


def reports(lines):
    groups = {}
    for line in lines:
        if line.startswith(MARKER):
            sample = json.loads(line.removeprefix(MARKER))
            groups.setdefault(sample["rows"], []).append(sample)
    if list(groups) != list(GROUPS):
        raise ValueError("Expected the filtered syntheticMCPDefaultSearchCost log")
    return [summarize(rows, calls) for rows, calls in groups.items()]


if __name__ == "__main__":
    try:
        results = reports(sys.stdin)
    except (KeyError, IndexError, TypeError, ValueError) as error:
        sys.exit(f"Invalid default search samples: {error}")
    for result in results:
        print(json.dumps(result))
    quality = [row for row in results if row["group"] == "quality"]
    passed = sum(row["success"] for row in quality)
    cases = sum(row["cases"] for row in quality)
    print(f"Expected retrieval and evidence: {passed}/{cases}", file=sys.stderr)
    if passed / cases < .95 or any(result["flags"] for result in results):
        sys.exit("Default JSON search missed a target. See flags in each summary.")
