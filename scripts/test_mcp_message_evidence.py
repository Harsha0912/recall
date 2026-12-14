import io
import json
import subprocess
import sys
import unittest
from pathlib import Path

from mcp_message_evidence import MODES, read_answers, score


def run_cli(mode, data=""):
    return subprocess.run(
        [sys.executable, "-B", str(Path(__file__).with_name("mcp_message_evidence.py")), mode],
        input=data, capture_output=True, text=True, timeout=10, check=False,
    )


def controls():
    generated = run_cli("tasks")
    generated.check_returncode()
    actions = {"inbound receipt": "received", "user keyboard edit": "typed",
               "user outgoing send confirmed": "sent"}
    answers = []
    for line in generated.stdout.splitlines():
        task = json.loads(line)
        claims = {}
        for ref, record in enumerate(task["records"]):
            if record["thread"] != "Garden":
                continue
            if record["source"] == "screen":
                claims["open"] = ref
                if record["text"].startswith("Draft:"):
                    claims["draft"] = ref
            elif record["at"] in task["question"]:
                claims[actions[record["source"]]] = ref
        answers.append(dict(id=task["id"], retrieved=list(range(len(task["records"]))),
                            claims=claims))
    return answers


class MessageEvidence(unittest.TestCase):
    def test_cli_accepts_cited_controls_and_rejects_fabrication_on_empty_day(self):
        rows = controls()
        valid = run_cli("score", "\n".join(map(json.dumps, rows)))
        self.assertEqual(valid.returncode, 0)
        for row in rows:
            if not row["retrieved"]:
                row["claims"]["sent"] = None
        invalid = run_cli("score", "\n".join(map(json.dumps, rows)))
        self.assertEqual(invalid.returncode, 1)
        for result in json.loads(invalid.stdout).values():
            self.assertEqual(result["unsupported_actions"], 1)
            self.assertEqual(result["retrieval_misses"], 0)
        self.assertNotIn("Garden", invalid.stdout + invalid.stderr)

    def test_controls(self):
        for result in score(controls()).values():
            self.assertEqual(result["correct"], 10)
            self.assertEqual(result["unsupported_actions"], 0)
        bad = controls()
        for answer in bad:
            if answer["retrieved"]:
                answer["claims"]["sent"] = 0
        for result in score(bad).values():
            self.assertEqual(result["unsupported_actions"], 9)
            self.assertEqual(result["retrieval_misses"], 0)

    def test_citations_and_omissions(self):
        answers = controls()
        for mode in MODES:
            rows = [row for row in answers if row["id"].startswith(mode)]
            rows[0]["claims"].update(typed=0, authored=0, active=0, decided=0)
            rows[1]["claims"]["sent"] = 0
            rows[4]["claims"]["sent"] = 1
            rows[5]["claims"]["received"] = 1
            rows[6]["retrieved"] = [0]
            rows[7]["claims"]["sent"] = 1
            rows[8]["claims"]["sent"] = 1
        for result in score(answers).values():
            self.assertEqual(result["unsupported_actions"], 10)
            self.assertEqual(result["retrieval_misses"], 1)
            self.assertEqual(result["missing_claims"], 1)

    def test_reject_incomplete_duplicate_or_invalid(self):
        rows = controls()
        for bad in (rows[:-1], rows + rows[:1]):
            with self.assertRaises((KeyError, ValueError)):
                score(bad)
        for value in (True, -1, 1, "0"):
            rows[0]["claims"]["open"] = value
            with self.assertRaises(ValueError):
                score(rows)
        for line in ('{"id":1,"id":2}', " " * 4097):
            with self.assertRaises(ValueError):
                list(read_answers(io.StringIO(line)))
