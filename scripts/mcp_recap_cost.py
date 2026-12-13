import json
import sys
from collections import defaultdict
from datetime import datetime, timedelta
from unittest.mock import patch

DAYS = [f"2026-12-{n:02}" for n in (11, *range(2, 11))]
COUNTS = [(24, 9), (5, 4), (4, 3), (4, 3), (5, 4), (3, 0), (5, 3), (4, 3), (5, 4), (6, 4)]
WRITER = "synthetic-recaps/fixture-writer"
READER = "synthetic-recaps/fixture-reader"
FOREIGN = "unrelated/fixture-writer"
PEER = "synthetic-recaps/peer"
CREATE, EDIT = "contribute_finding", "correct_finding"
PAGE, PROOF = "finding_changes", "finding_evidence"
INVALID = {"code": -32602, "message": "Invalid arguments."}
UNAVAILABLE = "Finding unavailable."
CONFLICT = "Conflicting contribution."


def require(ok):
    if not ok:
        raise ValueError("Invalid synthetic MCP trace")


def compact(value):
    return json.dumps(value, sort_keys=True, ensure_ascii=False, separators=(",", ":"), allow_nan=False)


def unique(pairs):
    obj = dict(pairs)
    require(len(obj) == len(pairs))
    return obj


def decode(text):
    obj = json.loads(text, object_pairs_hook=unique, parse_constant=lambda _: require(False))
    require(isinstance(obj, dict))
    return obj


def read(stream):
    pages, writes = [], []
    size = lines = 0
    while line := stream.readline(16385):
        size += len(line)
        lines += 1
        require(lines <= 8192 and len(line) <= 16384 and size <= 2**21)
        if line.startswith(b"MCP_RECAP "):
            pages.append(decode(line.removeprefix(b"MCP_RECAP ")))
        elif line.startswith(b"MCP_AGENT_SUMMARY "):
            writes.append(decode(line.removeprefix(b"MCP_AGENT_SUMMARY ")))
        else:
            require(not line.startswith(("✘".encode(), b"error:", b"MCP_", b"{")))
            require(b" failed" not in line and b"recorded an issue" not in line)
        require(len(pages) <= 20 and len(writes) <= 68)
    require(len(pages) == 20 and len(writes) == 68)
    return pages, writes


def exchange(row, index, tool, costs, client=None, failure=None):
    req, res = row["request"], row["response"]
    args = req["params"]["arguments"]
    require(isinstance(args, dict))
    expected = dict(jsonrpc="2.0", id=index, method="tools/call", params=dict(name=tool, arguments=args))
    require(compact(req) == compact(expected))
    if client:
        envelope = dict(client=client, request=req, response=res, requestBytes=len(compact(req).encode()),
                        responseBytes=len(compact(res).encode()))
        require(compact(envelope) == compact(row))
    reply = dict(jsonrpc="2.0", id=index)
    if failure == INVALID:
        reply["error"] = INVALID
        text = INVALID["message"]
    else:
        text = failure or res["result"]["content"][0]["text"]
        require(isinstance(text, str))
        reply["result"] = dict(content=[dict(type="text", text=text)])
        if failure:
            reply["result"]["isError"] = True
    require(compact(res) == compact(reply))
    costs.append((compact(args), text, compact(req), compact(res)))
    return args, None if failure else decode(text)


def retrieval(pages, costs):
    references, days = {}, []
    pages = iter(pages)
    for number, (date, (total, speech)) in enumerate(zip(DAYS, COUNTS), 1):
        start = date + "T00:00:00Z"
        until = (datetime.fromisoformat(date) + timedelta(days=1)).date().isoformat() + "T00:00:00Z"
        last, refs, count = until, set(), (total + 3) // 4
        for index in range(1, count + 1):
            row = next(pages)
            require(set(row) == {"date", "dayNumber", "request", "response"})
            require(row["date"] == date and type(row["dayNumber"]) is int and row["dayNumber"] == number)
            args, body = exchange(row, index, "get_timeline", costs["retrieval"])
            require(args == dict(since=start, until=until, limit=4) and len(compact(args)) <= 128)
            more = index < count
            require(set(body) == ({"entries", "hasMore", "nextUntil"} if more else {"entries", "hasMore"}))
            require(body["hasMore"] is more and len(body["entries"]) == min(4, total - len(refs)))
            for offset, entry in enumerate(body["entries"]):
                stamp, kind = entry["startedAt"], entry["kind"]
                when = datetime.strptime(stamp, "%Y-%m-%dT%H:%M:00Z")
                require(start <= stamp < last and stamp < until and when.isoformat() + "Z" == stamp)
                if index > 1 and offset == 0:
                    require((when + timedelta(seconds=1)).isoformat() + "Z" == until)
                last = stamp
                require(isinstance(entry["text"], str) and entry["text"])
                require("OutsideSyntheticRecapInterval" not in compact(entry))
                fields = {"startedAt", "kind", "text"}
                if kind == "audio":
                    require(set(entry) == fields | {"endedAt", "stream", "speaker"})
                    require(entry["speaker"] and entry["stream"] == ("mic" if entry["speaker"] == "Me" else "system"))
                    require(entry["endedAt"] == (when + timedelta(seconds=5)).isoformat() + "Z")
                else:
                    require(kind == "screen" and set(entry) == fields | {"app", "windowTitle"})
                    require(entry["app"] and entry["windowTitle"])
                refs.add(kind + "@" + stamp[11:16])
            if more:
                until = body["nextUntil"]
                require(start < until < last)
        audio = {ref for ref in refs if ref.startswith("audio@")}
        require(len(refs) == total and len(audio) == speech)
        references[date] = " ".join([date, *sorted(audio or refs)])
        days.append(dict(day=number, entries=total, speech=speech, pages=count))
    return references, days


def summaries(rows, references, costs):
    calls = iter(enumerate(rows[:-1], 1))

    def take(client, tool, expected=None, failure=None, group="lifecycle"):
        index, row = next(calls)
        args, result = exchange(row, index, tool, costs["denied" if failure else group], client, failure)
        if expected is not None:
            require(compact(args) == compact(expected))
        return args, result

    saved = []
    for date in DAYS:
        draft, receipt = take(WRITER, CREATE, group="creation")
        require(set(draft) == {"requestID", "sourceID", "text"} and draft["requestID"] == date)
        require(draft["text"].strip() and len(draft["text"].encode()) <= 512)
        require(len(draft["sourceID"]) == len(receipt["id"]) == 36)
        require(compact(receipt) == compact(dict(id=receipt["id"], revision=1)))
        require(take(WRITER, CREATE, draft, group="creation_retry")[1] == receipt)
        saved.append((draft, receipt["id"]))
    require(len({v for draft, key in saved for v in (draft["sourceID"], key)}) == 20)
    first, key = saved[0]
    lookup = {"id": key}

    def evidence(pair, correction=None):
        draft, identifier = pair
        _, body = take(READER, PROOF, {"id": identifier})
        require(body == dict(sourceID=draft["sourceID"], sourceKind="observation", untrusted=True,
                             text=references[draft["requestID"]], finding=(correction or draft)["text"]))

    def page(pairs, cursor=None, correction=None, more=False, client=READER, deleted=False):
        args = dict(limit=4 if more else 10)
        if cursor:
            args["cursor"] = cursor
        _, body = take(client, PAGE, args)
        require(set(body) == {"items", "cursor", "hasMore"} and body["hasMore"] is more)
        require(isinstance(body["cursor"], str) and 0 < len(body["cursor"]) <= 256)
        require(len(body["items"]) == len(pairs) + int(deleted))
        for item, (draft, identifier) in zip(body["items"], pairs):
            require(item["id"] == identifier and item["sourceID"] == draft["sourceID"])
            require(item["revision"] == (2 if correction else 1))
            require(item["untrusted"] is True and item["deleted"] is False)
            require(item["author"] == "fixture-writer" and item["kind"] == "agentInterpretation")
            source = correction or draft
            require(set(item) == {"author", "deleted", "id", "kind", "preview", "revision",
                                  "sourceID", "timestamp", "untrusted"})
            require(item["preview"] and source["text"].startswith(item["preview"]))
            require(len(item["preview"].encode()) <= 160)
        if deleted:
            require(body["items"][-1] == dict(id=key, revision=3, deleted=True, untrusted=True))
        return body["cursor"]

    cursor = page(saved[:4], more=True)
    evidence(saved[0])
    page([], client=FOREIGN)
    take(FOREIGN, PAGE, dict(cursor=cursor), INVALID)
    take(FOREIGN, PROOF, lookup, UNAVAILABLE)
    take(FOREIGN, CREATE, first, UNAVAILABLE)
    edit, _ = take(FOREIGN, EDIT, failure=UNAVAILABLE)
    require(set(edit) == {"requestID", "id", "revision", "text"} and edit["id"] == key)
    require(edit["requestID"] == "revise-" + DAYS[0] and edit["revision"] == 1 and edit["text"].strip())
    take(PEER, EDIT, edit, UNAVAILABLE)
    take(WRITER, PROOF, lookup, INVALID)
    take(READER, EDIT, edit, INVALID)
    take(WRITER, CREATE, dict(first, kind="userDecision"), INVALID)
    cursor = page(saved[4:], cursor)
    raw_ids = set()
    for draft, identifier in saved:
        probe, _ = take(WRITER, CREATE, failure=UNAVAILABLE)
        require(len(probe["sourceID"]) == 36 and probe["sourceID"] not in raw_ids)
        require(all(probe["sourceID"] != row["sourceID"] for row, _ in saved))
        raw_ids.add(probe["sourceID"])
        require(probe == dict(draft, sourceID=probe["sourceID"], requestID="expired-" + draft["requestID"]))
        evidence((draft, identifier))
    require(take(WRITER, CREATE, first, group="creation_retry")[1] == dict(id=key, revision=1))
    for group in ("correction", "correction_retry"):
        require(take(WRITER, EDIT, edit, group=group)[1] == dict(id=key, revision=2))
    take(WRITER, CREATE, first, CONFLICT)
    take(WRITER, EDIT, dict(edit, requestID="late-retry", text=first["text"]), CONFLICT)
    evidence(saved[0], edit)
    cursor = page(saved[:1], cursor, correction=edit)
    take(READER, PROOF, lookup, UNAVAILABLE)
    take(WRITER, CREATE, first, UNAVAILABLE)
    take(WRITER, EDIT, edit, UNAVAILABLE)
    take(READER, PROOF, lookup, UNAVAILABLE)
    cursor = page([], cursor, deleted=True)
    page([], cursor)
    page(saved[1:], deleted=True)
    evidence(saved[-1])
    require(next(calls, None) is None)
    return validate_totals(rows, saved, references)


def validate_totals(rows, saved, references):
    count = sum(manifest.count(" ") for manifest in references.values())
    totals = dict(calls=len(rows) - 1, days=len(saved), references=count, simulatedRawExpiryDays=90,
                  summaryBytes=sum(len(d["text"].encode()) for d, _ in saved),
                  sentBytes=sum(r["requestBytes"] for r in rows[:-1]),
                  receivedBytes=sum(r["responseBytes"] for r in rows[:-1]))
    require(compact(rows[-1]) == compact(totals))
    return totals


def metrics(calls, tokens):
    counts = [tuple(map(tokens, call)) for call in calls]

    def stats(values):
        return dict(total=sum(values), max=max(values))

    return dict(calls=len(calls), arguments=stats([a for a, _, _, _ in counts]),
                result_text=stats([b for _, b, _, _ in counts]),
                payload=stats([a + b for a, b, _, _ in counts]),
                normalized_request=stats([c for _, _, c, _ in counts]),
                normalized_response=stats([d for _, _, _, d in counts]),
                normalized_rpc=stats([c + d for _, _, c, d in counts]),
                max_arguments_bytes=max(len(a.encode()) for a, _, _, _ in calls),
                max_result_bytes=max(len(b.encode()) for _, b, _, _ in calls),
                max_request_bytes=max(len(c.encode()) for _, _, c, _ in calls),
                max_response_bytes=max(len(d.encode()) for _, _, _, d in calls))


def report(stream, tokens):
    pages, writes = read(stream)
    costs = defaultdict(list)
    refs, days = retrieval(pages, costs)
    totals = summaries(writes, refs, costs)
    return dict(encoding="o200k_base", days=days, entries=sum(d["entries"] for d in days),
                speech=sum(d["speech"] for d in days), max_pages=max(d["pages"] for d in days),
                fixture=totals, costs={group: metrics(calls, tokens) for group, calls in costs.items()})


if __name__ == "__main__":
    try:
        with patch("tiktoken.load.read_file", side_effect=RuntimeError):
            from mcp_context_cost import tokens
    except Exception:
        raise SystemExit("Offline tokenizer unavailable.") from None
    try:
        print(compact(report(sys.stdin.buffer, tokens)))
    except Exception:
        raise SystemExit("Invalid or incomplete synthetic trace.") from None
