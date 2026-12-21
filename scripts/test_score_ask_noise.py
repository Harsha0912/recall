import json
from pathlib import Path
import runpy
import unittest


module = runpy.run_path(str(Path(__file__).with_name("score_ask_noise.py")))
fixture = module["fixture"]
score = module["score"]


def ideal(split="base"):
    return [dict(id=i, ms=10, weak=False, complete=True,
                 hits=[r["target"]] if r["target"] else [])
            for i, r in fixture("truth").items() if r["split"] == split]


def grade(rows, split="base"):
    return score(json.dumps(rows).encode(), split)


def first(rows, positive):
    for row in rows:
        if bool(row["hits"]) == positive:
            return row
    raise AssertionError


class AskNoiseTests(unittest.TestCase):
    def test_ideal_rows_pass(self):
        for split, total in (("base", 13), ("held", 6)):
            report = grade(ideal(split), split)
            self.assertEqual(report["top"], {"1": total, "3": total, "5": total})
            self.assertTrue(report["retrieval_pass"])
            self.assertEqual(report["noise_first"], 0)

    def test_leading_noise_keeps_the_target_second(self):
        rows = ideal()
        row = first(rows, True)
        row["hits"] = ["noise-100", row["hits"][0]]
        report = grade(rows)
        self.assertEqual(report["ranks"][row["id"]], 2)
        self.assertEqual(report["top"]["1"], 12)
        self.assertEqual(report["noise_first"], 1)
        self.assertEqual(report["noise_hits"], 1)

    def test_trailing_noise_keeps_the_target_first(self):
        rows = ideal()
        row = first(rows, True)
        row["hits"] = [row["hits"][0], "noise-100"]
        report = grade(rows)
        self.assertEqual(report["ranks"][row["id"]], 1)
        self.assertEqual(report["noise_first"], 0)
        self.assertTrue(report["retrieval_pass"])

    def test_noise_only_reply_to_a_no_answer_question_is_not_empty(self):
        rows = ideal()
        row = first(rows, False)
        row["hits"] = ["noise-100"]
        report = grade(rows)
        self.assertFalse(report["negatives"][row["id"]])
        self.assertFalse(report["weak_excused_negatives"][row["id"]])
        self.assertFalse(report["retrieval_pass"])
        row["weak"] = True
        report = grade(rows)
        self.assertFalse(report["negatives"][row["id"]])
        self.assertTrue(report["weak_excused_negatives"][row["id"]])
        self.assertFalse(report["retrieval_pass"])

    def test_bad_or_repeated_ids_are_caught(self):
        rows = ideal()
        first(rows, True)["hits"].append("noise-x")
        with self.assertRaises(ValueError):
            grade(rows)
        rows = ideal()
        first(rows, True)["hits"] += ["noise-7", "noise-7"]
        self.assertEqual(grade(rows)["duplicates"], 1)
        rows = ideal()
        del rows[0]["weak"]
        with self.assertRaises(ValueError):
            grade(rows)


if __name__ == "__main__":
    unittest.main()
