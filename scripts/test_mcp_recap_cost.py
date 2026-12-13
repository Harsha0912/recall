import io
import unittest
from collections import defaultdict
from datetime import datetime, timedelta

import mcp_recap_cost as cost


def message(number, tool, args, text, client=None):
    request = dict(id=number, jsonrpc="2.0", method="tools/call",
                   params=dict(name=tool, arguments=args))
    response = dict(id=number, jsonrpc="2.0", result=dict(content=[dict(type="text", text=text)]))
    row = dict(request=request, response=response)
    if client:
        row.update(client=client, requestBytes=len(cost.compact(request).encode()),
                   responseBytes=len(cost.compact(response).encode()))
    return row


def timeline():
    pages = []
    for n, (date, (total, speech)) in enumerate(zip(cost.DAYS, cost.COUNTS), 1):
        start = datetime.fromisoformat(date)
        until = start + timedelta(days=1)
        entries = []
        for number in range(total):
            stamp = start + timedelta(minutes=total - number)
            entry = dict(startedAt=stamp.isoformat() + "Z", text="synthetic")
            if number < speech:
                end = (stamp + timedelta(seconds=5)).isoformat() + "Z"
                entry.update(kind="audio", speaker="A", stream="system", endedAt=end)
            else:
                entry.update(kind="screen", app="synthetic", windowTitle="display")
            entries.append(entry)
        for offset in range(0, total, 4):
            args = dict(since=start.isoformat() + "Z", until=until.isoformat() + "Z", limit=4)
            page = dict(entries=entries[offset:offset+4], hasMore=offset+4 < total)
            if page["hasMore"]:
                until = start + timedelta(minutes=total-offset-4, seconds=1)
                page["nextUntil"] = until.isoformat() + "Z"
            row = message(offset//4 + 1, "get_timeline", args, cost.compact(page))
            pages.append(dict(row, date=date, dayNumber=n))
    return pages


class RecapCostTests(unittest.TestCase):
    def test_retrieval_and_aggregate_only_cost(self):
        groups = defaultdict(list)
        refs, days = cost.retrieval(timeline(), groups)
        self.assertEqual(sum(v.count(" ") for v in refs.values()), 40)
        self.assertEqual(sum(d["speech"] for d in days), 37)
        self.assertEqual(sum(d["entries"] for d in days), 65)
        result = cost.metrics(groups["retrieval"], len)
        self.assertEqual(result["calls"], 20)
        self.assertGreater(result["normalized_rpc"]["total"], result["payload"]["total"])
        self.assertNotIn("synthetic", cost.compact(result))

    def test_repeated_page_missing_entry_cut_and_cursor(self):
        for change in ("repeat", "missing", "cut", "cursor", "speaker", "failed"):
            with self.subTest(change=change), self.assertRaises(ValueError):
                pages = timeline()
                item = pages[0]["response"]["result"]["content"][0]
                page = cost.decode(item["text"])
                if change == "repeat":
                    pages[1] = pages[0]
                elif change == "missing":
                    page["entries"].pop()
                elif change == "cut":
                    page["entries"][0]["truncated"] = True
                elif change == "speaker":
                    page["entries"][0]["speaker"] = ""
                elif change == "failed":
                    pages[0]["response"]["result"]["isError"] = True
                else:
                    page["nextUntil"] = page["nextUntil"].replace("01Z", "02Z")
                item["text"] = cost.compact(page)
                cost.retrieval(pages, defaultdict(list))

    def test_missing_extra_duplicate_failed_and_oversize(self):
        pages = b"MCP_RECAP {}\n" * 20
        writes = b"MCP_AGENT_SUMMARY {}\n" * 68
        valid = pages + writes
        self.assertEqual([len(v) for v in cost.read(io.BytesIO(valid))], [20, 68])
        for bad in (writes, pages, valid + pages, valid + b"Test run failed\n",
                    valid + b"x"*16385, valid + b"x\n"*8192,
                    b'MCP_RECAP {"a":1,"a":2}\n' + valid):
            with self.assertRaises(ValueError):
                cost.read(io.BytesIO(bad))

    def test_envelopes_ids_bytes_and_nested_duplicate_keys(self):
        for change in ("client", "id", "bytes", "extra", "duplicate", "bool", "role"):
            with self.subTest(change=change), self.assertRaises(ValueError):
                body = '{"a":1,"a":2}' if change == "duplicate" else "{}"
                row = message(1, cost.CREATE, {}, body, cost.WRITER)
                if change == "client":
                    row["client"] = cost.FOREIGN
                elif change == "id":
                    row["response"]["id"] = 2
                elif change == "bool":
                    row["request"]["id"] = True
                elif change == "bytes":
                    row["responseBytes"] += 1
                elif change == "extra":
                    row["extra"] = True
                elif change == "role":
                    row["request"]["params"]["name"] = cost.EDIT
                cost.exchange(row, 1, cost.CREATE, [], cost.WRITER)

    def test_invalid_arguments_count_the_error_message(self):
        row = message(1, cost.PROOF, {}, "unused", cost.WRITER)
        row["response"] = dict(id=1, jsonrpc="2.0", error=cost.INVALID)
        row["responseBytes"] = len(cost.compact(row["response"]).encode())
        calls = []
        cost.exchange(row, 1, cost.PROOF, calls, cost.WRITER, cost.INVALID)
        self.assertEqual(calls[0][1], cost.INVALID["message"])

    def test_changed_retry_receipt_is_rejected(self):
        args = dict(requestID=cost.DAYS[0], text="summary", sourceID="A"*36)
        calls = [
            message(i, cost.CREATE, args, cost.compact(dict(id=key*36, revision=1)), cost.WRITER)
            for i, key in enumerate(("B", "C"), 1)
        ]
        with self.assertRaises(ValueError):
            cost.summaries(calls + [{}], {}, defaultdict(list))

    def test_fixture_totals_must_agree(self):
        row = dict(requestBytes=4, responseBytes=9)
        saved = [(dict(text="é"), "key")]
        refs = {"day": "day audio@01:00"}
        totals = dict(calls=1, days=1, references=1, simulatedRawExpiryDays=90,
                      summaryBytes=2, sentBytes=4, receivedBytes=9)
        self.assertEqual(cost.validate_totals([row, totals], saved, refs), totals)
        for key in totals:
            with self.subTest(key=key), self.assertRaises(ValueError):
                cost.validate_totals([row, dict(totals, **{key: 0})], saved, refs)


if __name__ == "__main__":
    unittest.main()
