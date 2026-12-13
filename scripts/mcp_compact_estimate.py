import json
import sys
from datetime import datetime
from urllib.parse import urlsplit

from mcp_context_cost import TASKS, distribution, text, tokens


def compact(hit):
    stamp = datetime.fromisoformat(hit["startedAt"].replace("Z", "+00:00"))
    host = urlsplit(hit.get("url", "")).hostname
    title = hit.get("windowTitle", "")
    source = hit.get("app") or hit.get("speaker", "")
    header = f"{stamp:%Y-%m-%d %H:%M} {hit['kind']} {source} | {title}"
    if host:
        header += f" ({host})"
    return header.rstrip() + "\n" + hit["snippet"]


def compare(rows, calls):
    if [c["params"]["arguments"]["q"] for c in calls] != list(TASKS) * 5:
        raise ValueError("Incomplete baseline trials")
    original, estimate = [], []
    for call in calls:
        raw = text(call)
        hits = json.loads(raw)["results"]
        rendered = "\n\n".join(map(compact, hits)) or "No results."
        original.append(tokens(raw))
        estimate.append(tokens(rendered))
    print(json.dumps(dict(
        rows=rows,
        json=distribution(original),
        estimated_compact=distribution(estimate),
        json_per_session=sum(original) // 5,
        estimated_compact_per_session=sum(estimate) // 5,
    )))


if __name__ == "__main__":
    groups = {}
    for line in sys.stdin:
        if line.startswith("MCP_SAMPLE "):
            sample = json.loads(line.removeprefix("MCP_SAMPLE "))
            if sample["params"].get("name") == "search":
                groups.setdefault(sample["rows"], []).append(sample)
    if list(groups) != [8, 128, 2048]:
        raise SystemExit("Expected the syntheticMCPContextCost log")
    for size, calls in groups.items():
        compare(size, calls)
