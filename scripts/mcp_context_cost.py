import json
import math
import re
import statistics
import sys

import tiktoken


TASKS = {
    "Atlas": ("What is next for Atlas?", "rotate logs", {0, 1}),
    "Beacon": ("When does Beacon roll out now?", "friday", {3}),
    "Cedar": ("Which color did we settle on for Cedar?", "conflict", {4, 5}),
    "Delta": ("Which region did we pick for Delta?", "north", {6}),
    "Elm": ("What did we decide for Elm?", "unknown", set()),
}
TOKENIZER = tiktoken.get_encoding("o200k_base")


def tokens(value):
    if not isinstance(value, str):
        value = json.dumps(value, sort_keys=True, ensure_ascii=False, separators=(",", ":"))
    return len(TOKENIZER.encode_ordinary(value))


def distribution(values):
    ordered = sorted(values)
    return dict(
        median=statistics.median(ordered),
        p95=ordered[math.ceil(.95 * len(ordered)) - 1],
        low=ordered[0],
        high=ordered[-1],
    )


def grade(query, hits):
    _, expected, sources = TASKS[query]
    claims = set()
    corrections = set()
    cited = {}
    snippets = []
    for hit in hits:
        text = hit["snippet"].replace("**", "").strip().lower()
        snippets.append(text)
        match = re.search(r"(?:next step is to|rollout is|color is|region is) ([a-z ]+)", text)
        if not match or query.lower() not in text:
            continue
        claim = match.group(1)
        claims.add(claim)
        if "correction" in text:
            corrections.add(claim)
        for index in sources:
            if (
                hit.get("windowTitle") == f"Note {index}"
                and hit.get("app") == "Notebook"
                and hit.get("startedAt") == f"2025-01-01T00:{index:02}:00Z"
            ):
                cited[index] = claim
    answers = corrections or claims
    answer = "conflict" if len(answers) > 1 else next(iter(answers), "unknown")
    if expected == "conflict":
        evidence = cited == {4: "blue", 5: "red"}
    elif sources:
        evidence = expected in cited.values()
    else:
        evidence = not hits
    return dict(
        answer=answer,
        correct=answer == expected,
        evidence=evidence,
        success=evidence and answer == expected,
        hits=len(hits),
        duplicates=len(snippets) - len(set(snippets)),
    )


def text(sample):
    block, = sample["result"]["content"]
    return block["text"]


def report(rows, samples):
    init, listing, context, *calls = samples
    if (
        init["method"] != "initialize"
        or listing["method"] != "tools/list"
        or context["params"]["name"] != "get_current_context"
        or len(calls) != 5 * len(TASKS)
    ):
        raise ValueError("Incomplete session")
    fixed = dict(
        schema=tokens(listing["result"]["tools"]),
        instructions=tokens(init["result"]["instructions"]),
        briefing=tokens(text(context)),
        briefing_call=tokens(context["params"]),
        retries=0,
    )
    prompts = sum(tokens(task[0]) for task in TASKS.values())
    for mode in ["none", "json"]:
        scores = {}
        results, arguments, timings, totals = [], [], [], []
        overhead = fixed if mode == "json" else dict.fromkeys(fixed, 0)
        width = len(TASKS)
        for i, call in enumerate(calls):
            query = list(TASKS)[i % width]
            params = call["params"]
            if params != {"name": "search", "arguments": {"q": query, "limit": 5}}:
                raise ValueError("Unexpected task or budget")
            hits = json.loads(text(call))["results"] if mode == "json" else []
            if len(hits) > 5:
                raise ValueError("Search limit exceeded")
            score = grade(query, hits)
            if scores.setdefault(query, score) != score:
                raise ValueError("Unstable evidence across trials")
            results.append(tokens(text(call)) if mode == "json" else 0)
            arguments.append(tokens(params) if mode == "json" else 0)
            timings.append(round(call["nanos"] / 1e6, 3) if mode == "json" else 0)
            if (i + 1) % width == 0:
                totals.append(sum(overhead.values()) + sum(arguments[-width:]) + sum(results[-width:]))
        counts = {key: sum(s[key] for s in scores.values())
                  for key in ["correct", "success", "evidence", "hits", "duplicates"]}
        answers = sum(tokens(s["answer"]) for s in scores.values())
        ratio = counts["duplicates"] / counts["hits"] if counts["hits"] else None
        summary = dict(
            rows=rows,
            mode=mode,
            prompts=prompts,
            proxy_answers=answers,
            **overhead,
            search_call=distribution(arguments),
            result=distribution(results),
            incremental=distribution(totals),
            session=distribution([total + prompts + answers for total in totals]),
            search_ms=distribution(timings) if mode == "json" else None,
            duplicate_rate=ratio,
            **counts,
            tasks=scores,
        )
        if mode == "json":
            checks = {
                "schema": fixed["schema"] < 1500,
                "briefing": fixed["briefing"] <= 250,
                "incremental": max(totals) < 5000,
                "duplicates": ratio is not None and ratio < .05,
                **{name: score["success"] for name, score in scores.items()},
            }
            summary["flags"] = [name for name, passed in checks.items() if not passed]
        print(json.dumps(summary))


if __name__ == "__main__":
    groups = {}
    for line in sys.stdin:
        if line.startswith("MCP_SAMPLE "):
            sample = json.loads(line.removeprefix("MCP_SAMPLE "))
            groups.setdefault(sample["rows"], []).append(sample)
    if list(groups) != [8, 128, 2048]:
        raise SystemExit("Expected the filtered syntheticMCPContextCost test log")
    for size, samples in groups.items():
        report(size, samples)
