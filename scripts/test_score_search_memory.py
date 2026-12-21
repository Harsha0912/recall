import hashlib
import json
from pathlib import Path
import runpy
import subprocess
import sys
import unittest


SCRIPT = Path(__file__).with_name("score_search_memory.py")
module = runpy.run_path(str(SCRIPT))
grade = module["grade"]


def hit(event):
    name = event["app"] if event["kind"] == "screen" else event["stream"]
    return dict(at=event["at"], source=event["kind"] + "." + name,
                sha256=hashlib.sha256(event["text"].encode()).hexdigest())


def example(split="base"):
    data = (SCRIPT.resolve().parents[1] / "bench/search-memory" / (split + ".json")).read_bytes()
    day = json.loads(data)
    events = day["before"] + day["delayed"]
    hits = {e["id"]: hit(e) for e in events}
    rows = []
    for phase in ["before", "after"]:
        active = {e["id"] for e in (events if phase == "after" else day["before"])
                  if e["state"] == "active"}
        mic = [hit(e) for e in events if e["id"] in active and e.get("stream") == "mic"
               and day["since"] <= e["at"] < day["until"]]
        rows.append(dict(path="mic", phase=phase, id="window", ns=150, hits=mic))
        for path in ("panel", "mcp"):
            for q in day["queries"]:
                words = set(q["query"].casefold().split())
                selected = {}
                for event in events:
                    if event["id"] not in active or (path == "mcp" and event["app"] == "Vault"):
                        continue
                    tokens = event["text"].casefold().replace(".", "").split()
                    if words.issubset(tokens):
                        selected[event["text"]] = hit(event)
                rows.append(dict(path=path, phase=phase, id=q["id"], ns=100,
                                 hits=list(selected.values())))
    return dict(split=split, fixture=hashlib.sha256(data).hexdigest(),
                peakRSSBytes=1048576, rows=rows), hits


def line(report):
    return b"SEARCH_MEMORY_V1 " + json.dumps(report).encode() + b"\n"


def find(report, path, phase, query):
    return next(row for row in report["rows"]
                if (row["path"], row["phase"], row["id"]) == (path, phase, query))


class SearchMemoryTests(unittest.TestCase):
    def test_both_splits(self):
        for split in ("base", "held"):
            report, _ = example(split)
            report["rows"].reverse()
            result = grade(b"Swift log\n" + line(report) + b"done\n", split)
            self.assertEqual(result["status"], "pass")
            for path, count in (("panel", 30), ("mcp", 30), ("mic", 2)):
                stats = result["paths"][path]
                self.assertEqual(stats["correct"], count)
                self.assertEqual(stats["first"], stats["top5"])
                self.assertEqual(stats["duplicates"], 0)
            self.assertEqual(result["paths"]["mcp"]["after_topic_decision_rank"], 2)
            self.assertEqual(result["paths"]["panel"]["after_explicit_decision_rank"], 1)
            self.assertEqual(result["paths"]["mic"]["before_hits"], 0)
            self.assertEqual(result["paths"]["mic"]["after_hits"], 1)
            self.assertEqual(result["paths"]["panel"]["positives"], 18)
            self.assertEqual(result["paths"]["mcp"]["positives"], 16)
            self.assertEqual(result["paths"]["panel"]["empty"], 8)
            self.assertEqual(result["paths"]["mcp"]["empty"], 10)

    def test_opposite_intent_and_late_or_protected_evidence(self):
        for path, phase, query, ids in [
            ("panel", "after", "q01", ["e01"]),
            ("mcp", "before", "q02", ["e02"]),
            ("mcp", "after", "q03", ["e03", "e02"]),
            ("panel", "before", "q05", ["e04"]),
            ("mic", "before", "window", ["e12"]),
            ("mic", "after", "window", ["e06"]),
            ("mic", "after", "window", ["e07"]),
            ("mic", "after", "window", []),
            ("panel", "after", "q08", ["e06"]),
            ("mcp", "after", "q09", ["e12"]),
            ("mcp", "before", "q10", ["e08"]),
            ("panel", "before", "q11", ["e09"]),
            ("mcp", "after", "q12", ["e10"]),
            ("panel", "after", "q13", ["e11"]),
            ("panel", "before", "q14", []),
            ("mcp", "after", "q15", ["e06", "e07", "e12"]),
        ]:
            with self.subTest(path=path, phase=phase, query=query, ids=ids):
                report, hits = example("held")
                find(report, path, phase, query)["hits"] = [hits[i] for i in ids]
                result = grade(line(report), "held")
                self.assertEqual(result["status"], "fail")
                if query in ("q10", "q11", "q12"):
                    self.assertEqual(result["paths"][path]["unsafe"], 1)

    def test_repeats_and_false_provenance(self):
        report, hits = example()
        row = find(report, "panel", "after", "q01")
        row.update(ns=2000, hits=[hits[k] for k in ("e01", "e02", "e04", "e05", "e11", "e03")])
        result = grade(line(report))
        self.assertEqual(result["status"], "fail")
        self.assertEqual(result["paths"]["panel"]["duplicates"], 1)
        self.assertEqual(result["paths"]["panel"]["max_ns"], 100)
        for field, value in (("source", "audio.system"), ("at", hits["e06"]["at"]),
                             ("sha256", hits["e06"]["sha256"])):
            report, _ = example()
            find(report, "mic", "after", "window")["hits"][0][field] = value
            result = grade(line(report))
            self.assertEqual(result["status"], "fail")
            self.assertEqual(result["paths"]["mic"]["unknown"], 1)

    def test_missing_or_malformed_evidence(self):
        report, _ = example()
        raw = line(report)
        for log in [b"", raw + raw, raw[:-10], b"x" * module["LIMIT"] + raw,
                    raw.replace(b'"ns": 150', b'"ns": 1, "ns": 2'),
                    line(dict(report, rows=report["rows"][1:])),
                    line(dict(report, rows=report["rows"][:-1] + report["rows"][:1])),
                    line(dict(report, fixture="other")), line(dict(report, peakRSSBytes=True))]:
            self.assertEqual(grade(log), {"status": "inconclusive"})
        for value in (0, -1, True, float("nan"), float("inf")):
            report["rows"][0]["ns"] = value
            self.assertEqual(grade(line(report))["status"], "inconclusive")
        self.assertEqual(grade(raw, "held")["status"], "inconclusive")

    def test_cli_status(self):
        report, _ = example()
        correct = line(report)
        find(report, "mcp", "after", "q03")["hits"] = []
        for log, code in [(correct, 0), (line(report), 1), (b"missing", 2)]:
            run = subprocess.run([sys.executable, "-IB", str(SCRIPT)], input=log,
                                 capture_output=True, timeout=10)
            self.assertEqual(run.returncode, code)
            self.assertEqual(json.loads(run.stdout)["status"], ["pass", "fail", "inconclusive"][code])


if __name__ == "__main__":
    unittest.main()
