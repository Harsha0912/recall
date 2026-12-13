import json
import sys

from mcp_context_cost import TASKS, distribution, tokens


def cost(call):
    return tokens(call["params"]) + tokens(call["result"])


def setup(calls, role):
    init, listed = [c for c in calls if c["role"] == role and c["method"] != "tools/call"]
    return dict(
        schema=tokens(listed["result"]["tools"]),
        instructions=tokens(init["result"]["instructions"]),
    )


def grade(query, items, expanded, writers):
    previews = [hit["preview"] for hit in items]
    claims = set()
    sources = set()
    for hit in items:
        preview = hit["preview"]
        if "lunch order" in preview:
            continue
        claims.add(preview)
        receipt = writers.get(hit["id"])
        proof = expanded.get(hit["id"])
        if not receipt or not proof:
            continue
        author, source, index, revision, finding = receipt
        if (
            hit["author"] == author and hit["revision"] == revision
            and hit["kind"] == "agentInterpretation" and hit["untrusted"]
            and not hit["deleted"] and proof["untrusted"] and proof["sourceKind"] == "observation"
            and proof["sourceID"] == source == hit["sourceID"]
            and proof["finding"] == preview == finding
        ):
            sources.add(index)
    expected = {
        "Atlas": {"Atlas handoff. Next step is to rotate logs."},
        "Beacon": {"Beacon correction. Rollout is Friday."},
        "Cedar": {"Cedar proposal. Color is blue.", "Cedar proposal. Color is red."},
        "Delta": {"Delta decision. Region is north."},
        "Elm": set(),
    }
    correct = claims == expected[query]
    required = TASKS[query][2]
    evidence = bool(required & sources) if query == "Atlas" else sources == required
    if query == "Elm":
        evidence = not items
    ids = [hit["id"] for hit in items]
    stale = sum(query == "Beacon" and hit["revision"] != 2 for hit in items)
    return dict(
        correct=correct,
        evidence=evidence,
        success=correct and evidence,
        hits=len(items),
        duplicates=len(items) - len(set(previews)),
        replayed=len(items) - len(set(ids)),
        stale=stale,
        out_of_scope=len(items) if query == "Elm" else 0,
    )


def report(rows, calls):
    reader = setup(calls, "B")
    writer_setup = sum(sum(setup(calls, role).values()) for role in ["A", "C"])
    contributions, retries, corrections, pages = [], [], [], []
    writers = {}
    for call in calls:
        if call["method"] != "tools/call":
            continue
        params, result = call["params"], call["result"]
        name, args = params["name"], params["arguments"]
        if name == "contribute_finding":
            index = int(args["requestID"].removeprefix("create-"))
            if result["revision"] != 1 or call["role"] != ("C" if index == 5 else "A"):
                raise ValueError("Unexpected initial revision or author")
            if result["id"] in writers:
                if params != contributions[0]["params"] or result != contributions[0]["result"]:
                    raise ValueError("Unrelated writes returned the same receipt")
                retries.append(call)
            else:
                contributions.append(call)
                writers[result["id"]] = (call["role"], args["sourceID"], index, 1, args["text"])
        elif name == "correct_finding":
            role, source, index, _, _ = writers[args["id"]]
            if index != 2 or result != {"id": args["id"], "revision": 2} or role != call["role"]:
                raise ValueError("Correction changed identity")
            writers[args["id"]] = (role, source, 3, 2, args["text"])
            corrections.append(call)
        elif name == "search_findings":
            if call["role"] != "B" or len(result["items"]) > 2 or set(args) != {"q"}:
                raise ValueError("Expected default reader search")
            pages.append((args["q"], call, {}))
        elif name == "finding_evidence":
            expanded = pages[-1][2]
            if args["id"] in expanded or call["role"] != "B":
                raise ValueError("Repeated or misattributed evidence")
            expanded[args["id"]] = call
            result["text"] = "Original: " + writers[args["id"]][4]
        else:
            raise ValueError("Unexpected tool")
    if (len(contributions), len(corrections), len(retries)) != (7, 1, 1):
        raise ValueError("Expected seven creates, one correction and one retry")
    if [query for query, _, _ in pages] != list(TASKS) * 5:
        raise ValueError("Incomplete trials")
    scores, previews, expansions, times, totals = {}, [], [], [], []
    for query, page, expanded in pages:
        evidence = {key: call["result"] for key, call in expanded.items()}
        score = grade(query, page["result"]["items"], evidence, writers)
        if scores.setdefault(query, score) != score:
            raise ValueError("Inconsistent scores across trials")
        times.append(round(page["nanos"] / 1e6, 3))
        previews.append(tokens(page["result"]))
        expansions.extend(cost(call) for call in expanded.values())
        if query == "Atlas":
            totals.append(sum(reader.values()))
        totals[-1] += cost(page) + sum(cost(call) for call in expanded.values())
    counts = {
        key: sum(score[key] for score in scores.values())
        for key in ("correct", "evidence", "success", "hits", "duplicates", "replayed", "stale", "out_of_scope")
    }
    rate = counts["duplicates"] / counts["hits"] if counts["hits"] else None
    payload = distribution([tokens(call["params"]["arguments"]) for call in contributions])
    writer_total = writer_setup + sum(map(cost, contributions + corrections + retries))
    prompts = sum(tokens(task[0]) for task in TASKS.values())
    answers = sum(
        tokens(TASKS[key][1] if score["correct"] else "unknown")
        for key, score in scores.items()
    )
    checks = {
        "schema": reader["schema"] < 1500,
        "preview": max(previews) <= 500,
        "contribution": payload["median"] <= 100,
        "incremental": max(totals) < 5000,
        "duplicates": rate is not None and rate < .05,
        "replay": counts["replayed"] == counts["stale"] == counts["out_of_scope"] == 0,
        **{name: task["success"] for name, task in scores.items()},
    }
    print(json.dumps(dict(
        rows=rows,
        mode="findings",
        **reader,
        briefing=0,
        reader_retries=0,
        prompts=prompts,
        proxy_answers=answers,
        session=distribution([total + prompts + answers for total in totals]),
        preview=distribution(previews),
        search_call=distribution([tokens(page["params"]) for _, page, _ in pages]),
        search_ms=distribution(times),
        evidence_calls=len(expansions) // 5,
        evidence_per_session=sum(expansions) / 5,
        evidence_round_trip=distribution(expansions) if expansions else None,
        incremental=distribution(totals),
        writer_setup=writer_setup,
        contribution=payload,
        correction=cost(corrections[0]),
        writer_retry=cost(retries[0]),
        writer_total=writer_total,
        combined=distribution([total + writer_total for total in totals]),
        duplicate_rate=rate,
        **counts,
        tasks=scores,
        flags=[name for name, passed in checks.items() if not passed],
    )))


if __name__ == "__main__":
    groups = {}
    for line in sys.stdin:
        if line.startswith(("FINDING_SAMPLE ", "{")):
            sample = json.loads(line.removeprefix("FINDING_SAMPLE "))
            groups.setdefault(sample["rows"], []).append(sample)
    if list(groups) != [8, 128, 2048]:
        raise SystemExit("Expected the filtered syntheticMCPFindingCost log")
    for size, group in groups.items():
        report(size, group)
