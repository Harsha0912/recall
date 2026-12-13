import unittest

from check_mcp_cost import MODES, SIZES, TASKS, check


def summary(size, mode):
    tasks = {}
    for task in TASKS:
        ok = mode != "none" or task == "Elm"
        tasks[task] = dict(
            correct=ok, evidence=ok, success=ok, hits=int(ok and task != "Elm"),
            duplicates=0, replayed=0, stale=0, out_of_scope=0,
        )
    if mode == "none":
        return dict(
            rows=size, mode=mode, tasks=tasks, correct=1, evidence=1, success=1,
            duplicates=0, hits=0, duplicate_rate=None, schema=0, instructions=0,
            briefing=0, briefing_call=0, retries=0,
            incremental=dict(low=0, median=0, p95=0, high=0),
            search_call=dict(low=0, median=0, p95=0, high=0),
            result=dict(low=0, median=0, p95=0, high=0),
        )
    return dict(
        rows=size, mode=mode, tasks=tasks, correct=5, evidence=5, success=5,
        duplicates=0, replayed=0, stale=0, out_of_scope=0, evidence_calls=5, duplicate_rate=0,
        schema=1783 if mode == "json" else 225, briefing=0, incremental={"p95": 1500},
        preview={"p95": 240, "high": 260}, contribution={"median": 45},
    )


class ComparisonTests(unittest.TestCase):
    def setUp(self):
        self.rows = [summary(size, mode) for size in SIZES for mode in MODES]
        self.findings = self.rows[-1]

    def test_history_schema_stays_visible(self):
        self.assertEqual(len(check(self.rows)), 3)

    def test_no_recall_control_rejects_setup_and_hit_totals(self):
        for key in ("schema", "instructions", "briefing", "briefing_call", "retries", "hits"):
            with self.subTest(key=key), self.assertRaises(ValueError):
                check([{**self.rows[0], key: 1}] + self.rows[1:])

    def test_no_recall_control_rejects_hidden_task_hits(self):
        for task in TASKS:
            score = self.rows[0]["tasks"][task]
            score["hits"] = 1
            with self.subTest(task=task), self.assertRaises(ValueError):
                check(self.rows)
            score["hits"] = 0

    def test_no_recall_control_rejects_nonzero_distributions(self):
        for key in ("incremental", "search_call", "result"):
            for stat in ("low", "median", "p95", "high"):
                altered = {**self.rows[0][key], stat: 1}
                with self.subTest(key=key, stat=stat), self.assertRaises(ValueError):
                    check([{**self.rows[0], key: altered}] + self.rows[1:])

    def test_missing_size_duplicate_size_or_missing_task(self):
        for rows in (self.rows[:-1], self.rows + [self.findings]):
            with self.assertRaises(ValueError):
                check(rows)
        del self.findings["tasks"]["Cedar"]
        with self.assertRaises(ValueError):
            check(self.rows)

    def test_quality_and_scope_regressions(self):
        for key in ("correct", "success", "evidence", "duplicates", "replayed", "stale", "out_of_scope"):
            task = self.findings["tasks"]["Delta"]
            original = task[key]
            task[key] = not original
            with self.subTest(key=key), self.assertRaises(ValueError):
                check(self.rows)
            task[key] = original

    def test_budgets_and_evidence_coverage(self):
        for key, value in (
            ("schema", 1500), ("briefing", 251), ("incremental", {"p95": 5000}),
            ("preview", {"p95": 501, "high": 501}), ("contribution", {"median": 101}),
            ("evidence_calls", 4), ("duplicate_rate", .14),
        ):
            with self.subTest(key=key), self.assertRaises(ValueError):
                check(self.rows[:-1] + [{**self.findings, key: value}])


if __name__ == "__main__":
    unittest.main()
