import json
import unittest

from mcp_context_cost import tokens
from mcp_default_search_cost import (
    HINT, QUALITY, ROUNDS, WARNING, check_control, check_preview, reports, summarize,
)


def hit(index, snippet, title=None, day=1):
    return dict(
        app="Notebook", kind="screen", startedAt=f"2025-01-0{day}T00:{index:02}:00Z",
        windowTitle=title or f"Note {index}", snippet=snippet,
    )


def reply(hits, preview=False):
    return dict(mode="keyword", results=hits, note=WARNING + (" " + HINT if preview else ""))


def trials():
    hits = {
        "Atlas": [hit(0, "Atlas handoff. Next step is to rotate logs.")],
        "Beacon": [hit(3, "Beacon correction. Rollout is Friday."), hit(2, "Beacon rollout is Monday.")],
        "Cedar": [hit(4, "Cedar proposal. Color is blue."), hit(5, "Cedar proposal. Color is red.")],
        "Delta": [hit(7, "Delta lunch order."), hit(6, "Delta decision. Region is north.")],
        "Elm": [],
    }
    calls = []
    for query in QUALITY * ROUNDS:
        raw = json.dumps(reply(hits[query]))
        for args in [dict(q=query), dict(q=query, limit=20)]:
            calls.append(dict(
                method="tools/call", params=dict(name="search", arguments=args),
                result=dict(content=[dict(type="text", text=raw)]), nanos=1_500_000,
            ))
    return calls


class DefaultSearchCostTests(unittest.TestCase):
    def test_rejects_missing_swapped_or_overridden_calls(self):
        with self.assertRaises(ValueError):
            reports([])
        with self.assertRaises(ValueError):
            summarize(8, trials()[:-1])
        for index, override in [(0, dict(limit=20)), (0, dict(format="compact")), (1, dict(limit=5))]:
            calls = trials()
            calls[index]["params"]["arguments"].update(override)
            with self.assertRaises(ValueError):
                summarize(8, calls)

    def test_one_large_raw_reply_breaks_the_combined_budget_even_if_p95_passes(self):
        calls = trials()
        baseline = summarize(8, calls)
        self.assertEqual(baseline["flags"], [])
        self.assertEqual(baseline["default"]["search_ms"]["median"], 1.5)
        self.assertEqual(baseline["limit20"]["search_ms"]["p95"], 1.5)
        block = calls[-2]["result"]["content"][0]
        raw = block["text"]
        for _ in range(1024):
            if tokens(raw) >= 495:
                break
            raw += " \t\n"
        block["text"] = raw
        result = summarize(8, calls)
        self.assertEqual(result["success"], 5)
        self.assertEqual(result["within_budget"], 24)
        self.assertLessEqual(result["default"]["total"]["p95"], 500)
        self.assertEqual(result["default"]["output"]["high"], tokens(raw))
        self.assertLessEqual(tokens(raw), 500)
        self.assertIn("Elm input plus output exceeds 500", result["flags"])

    def test_rejects_forged_control_even_when_preview_matches(self):
        for change in [
            dict(startedAt="2025-01-01T00:02:00Z"), dict(windowTitle="Note 2"),
            dict(snippet="Atlas handoff. Next step is to rotate logs. Invented."),
            dict(app="Other"), dict(kind="audio"),
        ]:
            calls = trials()
            for call in calls[:2]:
                block = call["result"]["content"][0]
                payload = json.loads(block["text"])
                payload["results"][0].update(change)
                block["text"] = json.dumps(payload)
            with self.assertRaises(ValueError):
                summarize(8, calls)
        with self.assertRaises(ValueError):
            check_control(8, "Elm", [hit(1, "Unrelated")])

    def test_rejects_missing_recovery_route_and_reordered_preview(self):
        full = [hit(7, "Delta lunch order."), hit(6, "Delta decision. Region is north.")]
        for shown in [reply(full[:1]), reply(full[1:], True), reply([], True)]:
            with self.assertRaises(ValueError):
                check_preview("Delta", shown, reply(full))
        calls = trials()
        for index in range(6, len(calls), 10):
            calls[index]["result"]["content"][0]["text"] = json.dumps(reply(full[:1], True))
        self.assertIn("Delta retrieval", summarize(8, calls)["flags"])

    def test_common_requires_twenty_full_distinct_control_hits(self):
        full = []
        for i in range(20):
            body = " ".join(f"field{i}x{j}" for j in range(19))
            full.append(hit(i, f"Common entry {i}. {body}", f"Report {i}", 2))
        check_control(2075, "Common", full)
        check_preview("Common", reply(full[:1], True), reply(full))
        for last in [[], [full[0]], [dict(full[-1], snippet="Common entry 19.")]]:
            with self.assertRaises(ValueError):
                check_control(2075, "Common", full[:-1] + last)

    def test_equal_titles_require_both_distinct_sources(self):
        first = hit(25, "Twins approved the green proposal.", "Shared title", 2)
        second = hit(26, "Twins rejected the orange proposal.", "Shared title", 2)
        check_control(2075, "Twins", [first, second])
        for invalid in [[first], [first, first], [second, dict(first, snippet=second["snippet"])]]:
            with self.assertRaises(ValueError):
                check_control(2075, "Twins", invalid)

    def test_rejects_clipped_escaped_control_or_invented_excerpt(self):
        escaped = '"\\\t雪' * 48
        full = hit(24, "Escaping " + escaped + " end", "Quoted\n" + escaped, 2)
        check_control(2075, "Escaping", [full])
        clipped = dict(full, snippet="Escaping " + escaped[:12] + "…")
        with self.assertRaises(ValueError):
            check_control(2075, "Escaping", [clipped])
        del clipped["windowTitle"]
        check_preview("Escaping", reply([clipped], True), reply([full]))
        for bad in [dict(clipped, snippet="…"), dict(clipped, snippet="Escaping invented…"),
                    dict(clipped, startedAt="2025-01-02T00:25:00Z")]:
            with self.assertRaises(ValueError):
                check_preview("Escaping", reply([bad], True), reply([full]))


if __name__ == "__main__":
    unittest.main()
