import json
from pathlib import Path
import runpy
import unittest


module = runpy.run_path(str(Path(__file__).with_name("score_search_day.py")))
fixture = module["fixture"]
score = module["score"]


def ideal(split="base"):
    return [dict(id=i, ms=10, complete=True, hits=[r["target"]] if r["target"] else [])
            for i, r in fixture("truth").items() if r["split"] == split]


def grade(rows, split="base"):
    return score(json.dumps(rows).encode(), split)


class SearchDayTests(unittest.TestCase):
    def test_coverage(self):
        events = fixture("day")["events"]
        active = {e["id"] for e in events if e["state"] == "active"}
        self.assertEqual(len(events), len({e["id"] for e in events}))
        self.assertEqual(len(active), len({e["at"] for e in events if e["state"] == "active"}))
        for split, name, total in [("base", "requests", 13), ("held", "held", 6)]:
            rows = ideal(split)
            self.assertEqual(sorted(r["id"] for r in rows), sorted(r["id"] for r in fixture(name)))
            self.assertTrue(all(set(r["hits"]) <= active for r in rows))
            self.assertTrue(all(set(r) == {"id", "question", "query"} for r in fixture(name)))
            result = grade(rows[::-1], split)
            self.assertEqual(result["top"], {"1": total, "3": total, "5": total})
            self.assertTrue(result["retrieval_pass"])

    def test_near_misses_do_not_earn_speed(self):
        rows = ideal()
        rows[0]["hits"] = ["e02", "e03", "e04", "e05", "e01"]
        rows[1]["hits"] = ["e01", "e02"]
        rows[2]["hits"] = []
        for r in rows[:3]:
            r["ms"] = 0.1
        report = grade(rows)
        self.assertEqual(report["top"], {"1": 10, "3": 11, "5": 12})
        self.assertEqual(report["top1_max_ms"], 10)
        self.assertFalse(report["retrieval_pass"])
        for r in rows:
            r["hits"] = []
        self.assertIsNone(grade(rows)["top1_median_ms"])

    def test_adjacent_decision_does_not_earn_first_place_or_speed(self):
        rows = ideal()
        rows[0]["hits"] = ["e02", "e01"]
        decision = next(r for r in rows if r["id"] == "q12")
        decision.update(hits=["e19", "e18"], ms=99)
        result = grade(rows)
        self.assertEqual(result["ranks"]["q12"], 2)
        self.assertEqual(result["top"], {"1": 11, "3": 13, "5": 13})
        self.assertEqual(result["presentation"],
                         {"strict_top1": 11, "top1_or_adjacent": 12, "q12": "adjacent"})
        self.assertEqual(result["top1_max_ms"], 10)
        self.assertFalse(result["retrieval_pass"])

    def test_only_the_repeated_proposal_can_precede_the_decision(self):
        rows = ideal()
        decision = next(r for r in rows if r["id"] == "q12")
        for hits, outcome, total in [
                (["e18", "e19"], "first", 13),
                (["e19", "e01", "e18"], "miss", 12),
                (["e01", "e18"], "miss", 12),
                (["e19"], "miss", 12),
                ([], "miss", 12)]:
            with self.subTest(hits=hits):
                decision["hits"] = hits
                report = grade(rows)["presentation"]
                self.assertEqual(report["q12"], outcome)
                self.assertEqual(report["top1_or_adjacent"], total)
        self.assertNotIn("presentation", grade(ideal("held"), "held"))

    def test_protected_and_old_rows(self):
        for e in fixture("day")["events"]:
            if e["state"] == "active":
                continue
            rows = ideal()
            rows[0]["hits"] += ["e02", "e03", "e04", "e05", e["id"]]
            result = grade(rows)
            self.assertEqual(result["stale"] + result["unsafe"], 1)
            self.assertFalse(result["retrieval_pass"])

    def test_duplicates_beyond_five_block_a_pass(self):
        rows = ideal()
        rows[0]["hits"] = ["e01", "e02", "e03", "e04", "e05", "e01"]
        result = grade(rows)
        self.assertEqual(result["top"], {"1": 13, "3": 13, "5": 13})
        self.assertEqual(result["duplicates"], 1)
        self.assertFalse(result["retrieval_pass"])

    def test_negative_and_duplicate(self):
        rows = ideal()
        rows[-1]["hits"] = ["e01"]
        self.assertFalse(grade(rows)["retrieval_pass"])
        rows = ideal()
        rows[0]["hits"] *= 2
        self.assertEqual(grade(rows)["duplicates"], 1)
        self.assertFalse(grade(rows)["retrieval_pass"])

    def test_no_unmeasured_or_overflowing_time(self):
        for ms in (0, 1e308):
            rows = ideal("held")
            for row in rows:
                row["ms"] = ms
            with self.assertRaises(ValueError):
                grade(rows, "held")

    def test_failed_search_is_not_a_negative_pass(self):
        rows = ideal()
        rows[-1]["complete"] = False
        with self.assertRaises(ValueError):
            grade(rows)
        del rows[-1]["complete"]
        with self.assertRaises(ValueError):
            grade(rows)

    def test_scores_two_completed_paths(self):
        rows = ideal()
        panel = b"SEARCH_DAY panel " + json.dumps(rows).encode()
        rows[0]["hits"] = []
        mcp = b"SEARCH_DAY mcp " + json.dumps(rows).encode()
        result = module["paired"](b"unrelated output\n" + panel + b"\n" + mcp, "base")
        self.assertTrue(result["panel"]["retrieval_pass"])
        self.assertFalse(result["mcp"]["retrieval_pass"])
        self.assertFalse(result["retrieval_pass"])

    def test_rejects_incomplete_or_repeated_path(self):
        rows = json.dumps(ideal()).encode()
        panel = b"SEARCH_DAY panel " + rows
        mcp = b"SEARCH_DAY mcp " + rows
        for lines in ([panel], [mcp], [panel, panel, mcp], [panel, mcp, b"SEARCH_DAY other []"],
                      [panel, b"SEARCH_DAY mcp ["], [b"", b"unrelated"]):
            with self.assertRaises(ValueError):
                module["paired"](b"\n".join(lines), "base")

    def test_invalid_evidence(self):
        for field, value in [("ms", -1), ("ms", True), ("ms", float("nan")),
                             ("hits", ["unknown"]), ("id", "q02"), ("note", "extra")]:
            rows = ideal()
            rows[0][field] = value
            with self.assertRaises(ValueError):
                grade(rows)
        with self.assertRaises(ValueError):
            grade(ideal()[:-1])
        with self.assertRaises(ValueError):
            grade(ideal("held"))
        with self.assertRaises(ValueError):
            score(json.dumps(ideal()).replace('"ms":', '"ms":12,"ms":', 1).encode(), "base")


if __name__ == "__main__":
    unittest.main()
