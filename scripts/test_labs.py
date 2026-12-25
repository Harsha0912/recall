import json
import os
from pathlib import Path
import re
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))

import lab_cases as cases
import lab_ci
import lab_evidence as evidence
import labs


SOURCE = {"revision": "a" * 40, "tree": "b" * 40, "clean": True}
GOOD = {"sourceLater": 1, "hits": 1, "exact": 1, "later": 0}
RESTORE = "RELIABILITY_V1 " + json.dumps(GOOD)
RELIABILITY = cases.expected(["reliability"])


def log(tests, failure=None, skipped=None):
    rows = ["Test Suite 'Selected tests' started at 2026-01-01", "◇ Test run started."]
    for name, count in tests.items():
        if name == skipped:
            rows.append(f'➜ Test {name} skipped: "fixture unavailable"')
            continue
        rows.append(f"◇ Test {name} started.")
        suffix = "" if count == 1 else f" with {count} test cases"
        if count > 1:
            values = sorted(cases.INPUTS.get(name, ()))
            kind = "1 argument" if name.count(":") == 1 else "2 arguments"
            for n in range(count):
                arguments = values[n] if n < len(values) else f"index → {n}"
                rows.append(f"◇ Test case passing {kind} {arguments} to {name} started.")
        if name == failure:
            rows.append(f"✘ Test {name} recorded an issue at Test.swift:1:1: Expectation failed")
            rows.append(f"✘ Test {name}{suffix} failed after 0.002 seconds with 1 issue.")
        else:
            rows.append(f"✔ Test {name}{suffix} passed after 0.003 seconds.")
    summary = "failed after 0.1 seconds with 1 issue." if failure else "passed after 0.1 seconds."
    rows.append(f"Test run with {len(tests)} tests in 1 suite " + summary)
    return "\n".join(rows) + "\n"


def split(tests, failure=None, marks=None):
    groups = {}
    for name, count in tests.items():
        groups.setdefault(cases.IDS[name].split(".", 1)[0], {})[name] = count
    return "".join(log(group, failure if failure in group else None)
                   + (marks or {}).get(target, "") for target, group in groups.items())


def meeting(wrong_speakers=0):
    from meeting_lab_controls import correct, grade
    from meeting_lab_score import references

    rows = [correct(name, ref) for name, ref in references().items()]
    for row in rows:
        for turn in row["records"]:
            if wrong_speakers and turn[4] != "Me":
                turn[4:] = ["Me", "Me"]
                wrong_speakers -= 1
    return grade(b"\n".join(json.dumps(row).encode() for row in rows))


def meeting_log(row):
    return log({"generatedMeetings()": 1}) + "MEETING_LAB_RESULT " + json.dumps(row)


def search():
    paths = {
        k: dict(total=v, correct=v, duplicates=0, unknown=0, unsafe=0, empty=empty,
                positives=hits, first=hits, top5=hits)
        for k, v, hits, empty in (("panel", 30, 18, 8), ("mcp", 30, 16, 10), ("mic", 2, 1, 1))
    }
    paths["mic"].update(before_hits=0, after_hits=1)
    return dict(status="pass", split="base", peak_rss_bytes=100, failures=[], paths=paths)


class LabEvidence(unittest.TestCase):
    def test_known_hit_miss_and_damaged_answers(self):
        self.assertEqual(len(evidence.controls()), 5)
        self.assertEqual(evidence.restore_score(json.dumps(GOOD))["status"], "pass")
        for changes in ({"exact": 0}, {"later": 1}, {"hits": 2}, {"hits": 0, "exact": 0}):
            row = json.dumps(dict(GOOD, **changes))
            self.assertEqual(evidence.restore_score(row)["status"], "fail")

    def test_bad_fixture_is_unscored(self):
        for raw in ("", "{}", "[]", "null", '{"hits":0,"hits":1}', '{"n":NaN}', '{"n":1e999}',
                    json.dumps(dict(GOOD, later=False)), json.dumps(dict(GOOD, sourceLater=0)),
                    json.dumps(dict(GOOD, hits=-1)), json.dumps(dict(GOOD, stale=True))):
            with self.assertRaises(evidence.Inconclusive):
                evidence.restore_score(raw)
        for output in ("", RESTORE + "\n" + RESTORE, " " + RESTORE, RESTORE.replace("V1", "V2")):
            with self.assertRaises(evidence.Inconclusive):
                evidence.witness(output, "RELIABILITY")

    def test_exact_inventory_and_shared_cases(self):
        combined = cases.expected(cases.SWIFT)
        self.assertEqual((len(RELIABILITY), sum(RELIABILITY.values())), (23, 35))
        self.assertEqual(sum(cases.expected(["onboarding"]).values()), 80)
        self.assertEqual(sum(combined.values()), 122)
        command = labs.swift_command(combined)
        self.assertIn("--no-parallel", command)
        self.assertEqual(command[command.index("-j") + 1], "6")
        selected = re.compile(command[command.index("--filter") + 1])
        self.assertEqual(len(cases.IDS), 96)
        for test in combined:
            self.assertRegex(cases.IDS[test], selected)
            self.assertRegex(cases.IDS[test] + "/Tests.swift:10:2", selected)
            self.assertNotRegex("OtherTests.Suite/" + test, selected)
            self.assertNotRegex("RecallAppTests.UnrelatedSuite/" + test, selected)
        self.assertRegex("RecallAppTests.theMenuOpensNativeSearch()", selected)
        self.assertRegex("RecallAppTests.MeetingLabTests/generatedMeetings()", selected)
        self.assertRegex("RecallKitTests.aiSetupReconnectsAfterRecallMoves(_:age:)", selected)
        self.assertNotRegex("RecallAppTests.generatedMeetings()", selected)
        self.assertNotRegex("RecallAppTests.theMenuOpensNativeSearch()extra", selected)
        with self.assertRaises(evidence.Inconclusive):
            labs.swift_command({"unknown()": 1})
        for other in ("theWelcomeWindowSaysWhenTheMenuBarIconIsNotShowing()",
                      "initialCaptureGuardTests()", "newTheMenuOpensNativeSearch()",
                      "theMenuOpensNativeSearchWithLiveAccess()", "aiSetupReconnectsAfterRecallMoves()"):
            self.assertNotRegex("RecallAppTests." + other, selected)

    def test_every_listed_test_exists_in_its_module(self):
        functions = {}
        for test, test_id in cases.IDS.items():
            module = test_id.split(".", 1)[0]
            if module not in functions:
                functions[module] = {
                    name for path in (labs.ROOT / "Tests" / module).rglob("*.swift")
                    for name in re.findall(r"\bfunc `?(\w+)", path.read_text(encoding="utf-8"))
                }
            with self.subTest(test=test_id):
                self.assertIn(test.split("(", 1)[0], functions[module])

    def test_disagreement_or_missing_execution_cannot_pass(self):
        sample = {"alpha()": 1, "beta(_:)": 3}
        complete = log(sample)
        for text in ("", log({}), complete + complete, log({"other()": 1}), complete[:-8],
                     complete.replace("alpha() started.", "alpha() skipped."),
                     complete.replace("beta(_:) started.", "alpha() started."),
                     complete.replace("with 2 tests", "with 1 test"),
                     complete.replace("0.1 seconds.", "0.1 seconds with 1 issue."),
                     complete + "warning: No matching test cases were run\n",
                     complete.replace("0.003 seconds", "nan seconds"), log(sample, "alpha()")):
            with self.subTest(text=text[-80:]), self.assertRaises(evidence.Inconclusive):
                evidence.swift_results(0, text, sample)
        with self.assertRaises(evidence.Inconclusive):
            evidence.swift_results(1, complete, sample)

    def test_missing_case_only_blocks_its_lab(self):
        combined = cases.expected(["onboarding", "reliability"])
        for count in (None, 1, 3):
            sample = combined.copy()
            key = "codexFailedMoveRestoresOriginalConnection(interruption:)"
            if count is None:
                del sample[key]
            else:
                sample[key] = count
            results = evidence.swift_results(0, log(sample), combined)
            self.assertEqual(evidence.swift_report("onboarding", results)["status"], "pass")
            result = evidence.swift_report("reliability", results)
            self.assertEqual(result["status"], "inconclusive")
            self.assertEqual(result["missing_or_wrong_count"], [key])

    def test_skipped_tests_never_count_as_executed_or_failed(self):
        for key in ("codexFailedMoveRestoresOriginalConnection(interruption:)", cases.DRIVERS["reliability"]):
            complete = log(RELIABILITY, skipped=key)
            for output in (complete, complete.replace('skipped: "fixture unavailable"', 'skipped.')):
                rows = evidence.swift_results(0, output, RELIABILITY)
                report = evidence.swift_report("reliability", rows)
                self.assertEqual(report["status"], "inconclusive")
                self.assertEqual(report["skipped_tests"], [key])
                self.assertEqual(report["failed_tests"], [])
                self.assertEqual(report["observed_cases"], 35 - RELIABILITY[key])
                self.assertNotIn("fixture unavailable", json.dumps(report))
            for wrong in (complete.replace(key, "other()"),
                          complete.replace("skipped:", f"skipped.\n➜ Test {key} skipped:")):
                with self.assertRaises(evidence.Inconclusive):
                    evidence.swift_results(0, wrong, RELIABILITY)

    def test_case_totals_need_distinct_argument_records(self):
        key = "aiSetupReconnectsAfterRecallMoves(_:age:)"
        complete = log(RELIABILITY)
        rows = [line + "\n" for line in complete.splitlines() if " to " + key in line]
        self.assertEqual(len(rows), 10)
        for wrong in (complete.replace("".join(rows), ""), complete.replace(rows[1], ""),
                      complete.replace("".join(rows), rows[0] * 10),
                      complete.replace(rows[0], rows[0] * 2)):
            results = evidence.swift_results(0, wrong, RELIABILITY)
            report = evidence.swift_report("reliability", results)
            self.assertEqual(report["status"], "inconclusive")
            self.assertEqual(report["missing_or_wrong_count"], [key])
        with self.assertRaises(evidence.Inconclusive):
            evidence.swift_results(0, complete.replace("2 arguments", "1 argument"), RELIABILITY)

    def test_distinct_but_wrong_inputs_cannot_replace_a_boundary(self):
        combined = cases.expected(["onboarding", "reliability"])
        text = log(combined)
        self.assertEqual(text.count("age → 300 "), 2)
        self.assertEqual(text.count("age → 301 "), 2)
        for old, new, affected in (
            ("age → 300 ", "age → 302 ", ["onboarding", "reliability"]),
            ("app → .codex", "app → .other", ["onboarding", "reliability"]),
            ('"reject-moved"', '"other"', ["reliability"]),
            ("echo malformed", "echo other", ["onboarding"]),
            ("mcpServers", "otherServers", ["onboarding"]),
            ('listing → "invalid"', 'listing → "other"', ["onboarding"]),
        ):
            wrong = text.replace(old, new)
            self.assertNotEqual(text, wrong)
            results = evidence.swift_results(0, wrong, combined)
            for lab in ("onboarding", "reliability"):
                expected = "inconclusive" if lab in affected else "pass"
                self.assertEqual(evidence.swift_report(lab, results)["status"], expected)

    def test_multiline_arguments_and_failed_case(self):
        tests = {"profile(_:)": 2}
        text = log(tests, "profile(_:)").replace("index → 0", 'script → "first\nsecond"')
        text = text.replace("recorded an issue at", 'recorded an issue with 1 argument script → "first\nsecond" at')
        results = evidence.swift_results(1, text, tests)
        self.assertEqual(results["profile(_:)"], (2, "failed", 2))
        with self.assertRaises(evidence.Inconclusive):
            evidence.swift_results(1, text.replace('second" to profile(_:) started.', ""), tests)

    def test_search_measurement_and_incomplete_evidence(self):
        row = search()
        self.assertEqual(evidence.search_score(0, row)["observed_cases"], 62)
        row["paths"]["mcp"]["unsafe"] = 1
        with self.assertRaises(evidence.Inconclusive):
            evidence.search_score(0, row)
        row["paths"]["mcp"]["unsafe"] = 0
        row["paths"]["mic"]["correct"] -= 1
        row.update(status="fail", failures=[dict(path="mic", phase="after", id="window")])
        self.assertEqual(evidence.search_score(1, row)["status"], "fail")
        for bad in (dict(row, split="held"), dict(row, failures=[]), dict(row, paths={}),
                    dict(row, failures=row["failures"] * 2), dict(row, peak_rss_bytes=True),
                    dict(row, failures=[dict(path="mic", phase="after", id="q01")])):
            with self.assertRaises(evidence.Inconclusive):
                evidence.search_score(1, bad)
        with self.assertRaises(evidence.Inconclusive):
            evidence.search_score(0, row)

    def test_success_needs_the_expected_single_hits_and_empty_answers(self):
        for path in ("panel", "mcp", "mic"):
            for edited in (dict(positives=0, first=0, top5=0), dict(empty=0), dict(first=0)):
                row = search()
                row["paths"][path].update(edited)
                with self.assertRaises(evidence.Inconclusive):
                    evidence.search_score(0, row)
        for edited in (dict(before_hits=1), dict(after_hits=0), dict(after_hits=True)):
            row = search()
            row["paths"]["mic"].update(edited)
            with self.assertRaises(evidence.Inconclusive):
                evidence.search_score(0, row)

    def test_ci_requires_both_fragments_and_a_corroborated_notice(self):
        name = "aiSetupPreservesPreexistingEntries(_:)"
        sample = {name: 2}
        notice = "Finished. The temporary profile was removed."
        record = f"◇ Test case passing 1 argument app → .codex to {name} started."
        complete = log(sample)
        self.assertIn(record, complete)
        broken = record.replace(" started.", " sta" + notice + "\nrted.")
        noisy = notice + "\n" + complete.replace(record, broken)
        joined = []
        results = lab_ci.group_results(noisy, sample, {}, joined)
        self.assertEqual(joined, [name])
        self.assertEqual(results[name], (2, "passed", 3))
        with self.assertRaises(evidence.Inconclusive):
            evidence.swift_results(0, noisy, sample)
        for bad in (noisy.replace(notice + "\n", "", 1), noisy.replace("\nrted.", ""),
                    noisy.replace("\nrted.", "\nrted?"), noisy.replace(".codex", ".other"),
                    noisy.replace(broken, broken + "\n" + record),
                    noisy.replace(broken, record.replace(".codex", ".co" + notice + "\ndex"))):
            with self.assertRaises(evidence.Inconclusive):
                lab_ci.group_results(bad, sample, {}, [])


class LabIntegration(unittest.TestCase):
    def test_one_batch_runs_the_actual_graders_against_generated_answers(self):
        from test_score_search_memory import example, find, line

        example_data, _ = example()
        find(example_data, "mic", "after", "window")["hits"] = []
        observed = log(cases.expected(cases.SWIFT)) + RESTORE + "\n" + line(example_data).decode()
        observed += "MEETING_LAB_RESULT " + json.dumps(meeting()) + "\n"
        invoke = labs.invoke
        swift_calls = []

        def run(command, *args):
            if command[0] == "/usr/bin/swift":
                swift_calls.append(command)
                return 0, observed
            self.assertEqual(command[0:2], ["/usr/bin/python3", "-IB"])
            return invoke(command, *args)

        report = {"labs": {}}
        with tempfile.TemporaryDirectory() as scratch, patch.object(labs, "invoke", side_effect=run):
            env = dict(labs.BASE_ENV, HOME=scratch, TMPDIR=scratch)
            labs.swift_labs(list(cases.SWIFT), report, [], env)
        self.assertEqual(len(swift_calls), 1)
        self.assertEqual(report["swift_batch"]["observed_cases"], 122)
        self.assertEqual(report["swift_batch"]["selected"], sorted(cases.IDS.values()))
        self.assertEqual({k: v["status"] for k, v in report["labs"].items()},
                         dict(onboarding="pass", reliability="pass", search="fail", meeting="pass",
                              replay="pass"))
        self.assertEqual(set(report["labs"]["search"]["score"]["controls"]), cases.SEARCH_CONTROLS)

    def test_meeting_failures_are_measurements(self):
        row = meeting()
        self.assertEqual(evidence.meeting_score(meeting_log(row))["observed_cases"], 5)
        row["cases"][1]["metrics"]["false_me"] = 1
        with self.assertRaises(evidence.Inconclusive):
            evidence.meeting_score(meeting_log(row))
        row["cases"][1].update(failures=["false_me"], status="fail")
        row["status"] = "fail"
        result = evidence.meeting_score(meeting_log(row))
        self.assertEqual(result["status"], "fail")
        self.assertEqual(result["cases"]["mixed"]["failures"], ["false_me"])

    def test_wrong_speakers_fail_a_successful_swift_batch_with_incomplete_search(self):
        skipped = "aFailedCopyChangesNothingAndLeavesNoHalfBackup()"
        output = log(cases.expected(cases.SWIFT), skipped=skipped) + RESTORE + "\n"
        output += "MEETING_LAB_RESULT " + json.dumps(meeting(wrong_speakers=9))

        def execute(selected, report, temp):
            labs.swift_labs(selected, report, [], {})

        with patch.object(labs, "invoke", return_value=(0, output)), \
                patch.object(labs, "snapshot", return_value=SOURCE), \
                patch.object(labs, "execute", side_effect=execute):
            result = labs.run("all")
        self.assertEqual(result["swift_batch"]["exit"], 0)
        self.assertEqual(result["swift_batch"]["observed_cases"], 121)
        self.assertEqual(result["labs"]["reliability"]["status"], "inconclusive")
        self.assertEqual(result["labs"]["reliability"]["skipped_tests"], [skipped])
        self.assertEqual(result["labs"]["reliability"]["score"]["status"], "pass")
        self.assertEqual(result["labs"]["onboarding"]["status"], "pass")
        self.assertEqual(result["labs"]["replay"]["status"], "pass")
        self.assertEqual(result["labs"]["search"]["status"], "inconclusive")
        self.assertEqual(result["labs"]["meeting"]["status"], "fail")
        measured = result["labs"]["meeting"]["score"]["cases"].values()
        self.assertEqual(sum(row["metrics"]["false_me"] for row in measured), 9)
        self.assertEqual(evidence.EXITS[result["status"]], 1)

    def test_meeting_requires_matching_tests_controls_cases_and_timing(self):
        row = meeting()
        for bad in (dict(row, schema_version=True), dict(row, lab="other"), dict(row, synthetic=False),
                    dict(row, driver="other"), dict(row, processing_us=0), dict(row, limitations=[]),
                    dict(row, cases=[]), dict(row, cases=row["cases"][:-1] + row["cases"][:1]),
                    dict(row, controls=dict(row["controls"], count=0)),
                    dict(row, controls=dict(row["controls"], passed=["missing_turns"] * 35))):
            with self.assertRaises(evidence.Inconclusive):
                evidence.meeting_score(meeting_log(bad))

    def test_filtered_ci_observations_require_the_right_groups_and_markers(self):
        from test_score_search_memory import example, line

        sample, _ = example()
        held, _ = example("held")
        core = log({**lab_ci.CORE, "unrelatedCore()": 1}) + RESTORE + "\n"
        app = log({**lab_ci.APP, "unrelatedApp()": 1}) + line(sample).decode()
        app += "MEETING_LAB_RESULT " + json.dumps(meeting()) + "\n"
        observations = lab_ci.extract(core, app)
        self.assertNotIn("status", observations)
        self.assertEqual(observations["rejoined_case_starts"], [])
        damaged = "◇ Test case passing ent seed → 7 to unrelatedCore(seed:) started.\n"
        noisy = core.replace("◇ Test unrelatedCore()", damaged + "◇ Test unrelatedCore()")
        self.assertEqual(lab_ci.extract(noisy, app), observations)
        selected = damaged.replace("unrelatedCore(seed:)", "aiSetupRequiresInstallation(_:)")
        with self.assertRaises(evidence.Inconclusive):
            lab_ci.extract(noisy.replace(damaged, selected), app)
        self.assertEqual(observations["search"]["status"], "pass")
        self.assertIsNone(observations["held_search"])
        both = lab_ci.extract(core, app + line(held).decode())
        self.assertEqual(both["search"], observations["search"])
        self.assertEqual(both["held_search"]["split"], "held")
        self.assertEqual(both["held_search"]["status"], "pass")
        self.assertEqual(observations["meeting"]["status"], "pass")
        self.assertNotIn("unrelated", json.dumps(observations))
        self.assertEqual(set(observations["swift"]), set(cases.CI_LABS))
        with self.assertRaises(evidence.Inconclusive) as raised:
            lab_ci.extract(split(lab_ci.CORE) + RESTORE + "\n", app)
        self.assertEqual(str(raised.exception), "duplicate Swift run")
        replay = log({**lab_ci.APP, **cases.expected(["replay"]), "unrelatedApp()": 1})
        replay += app[app.index("Test run with "):].split("\n", 1)[1]
        self.assertEqual(lab_ci.extract(core, replay)["swift"], observations["swift"])
        for first, last in ((core, app + RESTORE), (core + core, app), (app, core),
                            (core, app.replace("generatedMeetings()", "unrelated()")),
                            (core, app.replace("SEARCH_MEMORY_V1 ", "SEARCH_MEMORY_V2 ")),
                            (core.replace("with 10 test cases", "with 9 test cases"), app),
                            (core, app.replace(line(sample).decode(), line(held).decode())),
                            (core, app + line(held).decode() * 2),
                            (core, app + line(dict(held, fixture="wrong")).decode()),
                            (core, app + line(sample).decode())):
            with self.assertRaises(evidence.Inconclusive):
                lab_ci.extract(first, last)

    def test_driver_failure_needs_a_valid_product_measurement(self):
        from test_score_search_memory import example, find, line

        driver = cases.DRIVERS["search"]
        transcript = log(cases.expected(["search"]), driver)
        fixture, _ = example()
        broken = dict(fixture, fixture="wrong")
        find(fixture, "mic", "after", "window")["hits"] = []
        invoke = labs.invoke
        for sample, expected in ((broken, "inconclusive"), (fixture, "fail")):
            def run(command, *args):
                if command[0] == "/usr/bin/swift":
                    return 1, transcript + line(sample).decode()
                return invoke(command, *args)

            report = {"labs": {}}
            with tempfile.TemporaryDirectory() as scratch, patch.object(labs, "invoke", side_effect=run):
                env = dict(labs.BASE_ENV, HOME=scratch, TMPDIR=scratch)
                labs.swift_labs(["search"], report, [], env)
            result = report["labs"]["search"]
            self.assertEqual(result["failed_tests"], [driver])
            self.assertEqual(result["status"], expected)
            self.assertEqual(result["score"]["status"], expected)

    def test_ci_success_does_not_hide_a_wrong_search_answer(self):
        from test_score_search_memory import example, find, line

        sample, _ = example()
        find(sample, "mcp", "after", "q03")["hits"] = []
        core = log(lab_ci.CORE) + RESTORE
        app = log(lab_ci.APP) + line(sample).decode() + "MEETING_LAB_RESULT " + json.dumps(meeting())
        result = lab_ci.extract(core, app)
        self.assertEqual(result["swift"]["search"]["status"], "pass")
        self.assertEqual(result["search"]["status"], "fail")
        self.assertEqual(result["search"]["failures"], [dict(path="mcp", phase="after", id="q03")])


class LabCommand(unittest.TestCase):
    def batch(self, code, output, selected=("reliability",)):
        report = {"labs": {}}
        with patch.object(labs, "invoke", return_value=(code, output)) as child:
            labs.swift_labs(list(selected), report, [], {})
        child.assert_called_once()
        return report["labs"]

    def test_successful_swift_needs_a_correct_restore(self):
        for tag, outcome in ((RESTORE, "pass"), ("", "inconclusive"),
                             (RESTORE + "\n" + RESTORE, "inconclusive"),
                             (RESTORE.replace('"later": 0', '"later": 1'), "fail")):
            result = self.batch(0, "ignored private log\n" + log(RELIABILITY) + tag)
            self.assertEqual(result["reliability"]["status"], outcome)
            self.assertNotIn("ignored private log", json.dumps(result))

    def test_measured_failure_survives_other_missing_labs(self):
        chosen = ["onboarding", "reliability"]
        tests = cases.expected(chosen)
        first = "aFailedCopyChangesNothingAndLeavesNoHalfBackup()"
        output = log(tests, first) + RESTORE
        result = self.batch(1, output, chosen)
        self.assertEqual(result["onboarding"]["status"], "pass")
        self.assertEqual(result["reliability"]["failed_tests"], [first])
        self.assertEqual(evidence.status([result["reliability"]["status"], "inconclusive"]), "fail")
        self.assertEqual(self.batch(1, "error: build failed")["reliability"]["status"], "inconclusive")

    def test_failed_drivers_cannot_supply_their_own_verdict(self):
        for lab, name in cases.DRIVERS.items():
            output = log(cases.expected([lab]), name)
            result = self.batch(1, output, [lab])[lab]
            self.assertEqual(result["failed_tests"], [name])
            self.assertEqual(result["status"], "inconclusive")
        failed = log(RELIABILITY, cases.DRIVERS["reliability"])
        self.assertEqual(self.batch(1, failed + RESTORE)["reliability"]["status"], "inconclusive")
        wrong = RESTORE.replace('"later": 0', '"later": 1')
        self.assertEqual(self.batch(1, failed + wrong)["reliability"]["status"], "fail")
        unrelated = log(RELIABILITY, "aFailedCopyChangesNothingAndLeavesNoHalfBackup()")
        self.assertEqual(self.batch(1, unrelated)["reliability"]["status"], "fail")

    def test_direct_exception_and_expectation_have_different_outcomes(self):
        test = "aFailedCopyChangesNothingAndLeavesNoHalfBackup()"
        failure = log(RELIABILITY, test) + RESTORE
        observed = self.batch(1, failure)["reliability"]
        self.assertEqual(observed["status"], "fail")
        self.assertEqual(observed["unscored_errors"], [])
        for text in ("Caught error: .outOfSpace", "Time limit exceeded", "Unknown issue"):
            result = self.batch(1, failure.replace("Expectation failed", text))["reliability"]
            self.assertEqual(result["status"], "inconclusive")
            self.assertEqual(result["unscored_errors"], [test])
            self.assertEqual(result["score"]["status"], "pass")
            self.assertNotIn(text, json.dumps(result))

    def test_failure_must_match_a_case_that_started(self):
        key = "aiSetupReconnectsAfterRecallMoves(_:age:)"
        report = log(RELIABILITY, key) + RESTORE
        detail = " with 2 arguments app → .codex, age → 300"
        valid = report.replace("recorded an issue at", "recorded an issue" + detail + " at")
        self.assertEqual(self.batch(1, valid)["reliability"]["status"], "fail")
        issue = next(row for row in valid.splitlines() if "recorded an issue" in row)
        early = valid.replace(issue + "\n", "").replace(f"Test {key} started.", f"Test {key} started.\n{issue}")
        for wrong in (report, early, valid.replace(detail, detail.replace("300", "302")),
                      valid.replace(detail, detail.replace("2 arguments", "1 argument")),
                      valid.replace(detail, detail.replace(".codex", ".unknown"))):
            result = self.batch(1, wrong)["reliability"]
            self.assertEqual(result["status"], "inconclusive")
            self.assertEqual(result["unscored_errors"], [key])
            self.assertEqual(result["missing_or_wrong_count"], [key])
            self.assertEqual(result["score"]["status"], "pass")

    def test_keyboard_fixture_error_is_not_a_failed_shortcut(self):
        key = "returnSearchesAndEscapeDismissesWithoutOpeningSetup()"
        report = log(cases.expected(["onboarding"]), key)
        for expression, status in (("NSEvent.keyEvent(with: .keyDown) → nil", "inconclusive"),
                                   ("window.performKeyEquivalent(with: event)", "fail")):
            text = report.replace("Expectation failed", "Expectation failed: " + expression)
            self.assertEqual(self.batch(1, text, ["onboarding"])["onboarding"]["status"], status)

    def test_replay_needs_every_pointer_and_back_case(self):
        tests = cases.expected(["replay"])
        self.assertEqual((len(tests), sum(tests.values())), (17, 18))
        result = self.batch(0, log(tests), ["replay"])["replay"]
        self.assertEqual((result["status"], result["observed_cases"]), ("pass", 18))
        self.assertEqual(set(result["journeys"]), set(cases.REPLAY))
        drag = "timelineZoomKeepsTheDefaultScrubAndExactEdges()"
        back = "anExpandedTimelineReturnsToTheSearchSizeAndScrollOnEscapeOrBack(atEnd:)"
        failed = self.batch(1, log(tests, drag), ["replay"])["replay"]
        self.assertEqual(failed["status"], "fail")
        self.assertEqual(failed["failed_tests"], [drag])
        self.assertEqual(failed["journeys"]["pointer and keys"], "fail")
        self.assertEqual(failed["journeys"]["back to search"], "pass")
        missing = dict(tests)
        del missing[drag]
        absent = self.batch(0, log(missing), ["replay"])["replay"]
        self.assertEqual(absent["status"], "inconclusive")
        self.assertEqual(absent["missing_or_wrong_count"], [drag])
        for wrong in (log(tests).replace("atEnd → true", "atEnd → false"),
                      log(tests).replace("atEnd → true", "atEnd → nil"),
                      log(tests, skipped=back)):
            result = self.batch(0, wrong, ["replay"])["replay"]
            self.assertEqual(result["status"], "inconclusive")
            self.assertEqual(result["missing_or_wrong_count"], [back])
        key = "openingTimelineRequiresOneFreshUnmodifiedForwardPress()"
        for expression, status in (("NSEvent.keyEvent(with: .keyDown) → nil", "inconclusive"),
                                   ("player.offset == 6.6", "fail")):
            text = log(tests, key).replace("Expectation failed", "Expectation failed: " + expression)
            self.assertEqual(self.batch(1, text, ["replay"])["replay"]["status"], status)
        selected = re.compile(labs.swift_command(tests)[-1])
        self.assertRegex("RecallAppTests.SearchDragTests/" + back, selected)
        for other in ("RecallAppTests." + back, "RecallAppTests.TimelineZoomTests/" + drag,
                      "RecallAppTests." + drag.replace("()", "WithLiveScreen()")):
            self.assertNotRegex(other, selected)

    def test_split_targets_need_one_complete_run_each(self):
        restore = {"RecallStorageTests": RESTORE + "\n"}
        text = split(RELIABILITY, marks=restore)
        self.assertEqual(text.count("Test run started."), 4)
        result = self.batch(0, text)["reliability"]
        self.assertEqual((result["status"], result["observed_cases"]), ("pass", 35))
        both = self.batch(0, split(cases.expected(["onboarding", "reliability"]), marks=restore),
                          ["onboarding", "reliability"])
        self.assertEqual({k: v["status"] for k, v in both.items()},
                         dict(onboarding="pass", reliability="pass"))
        storage = "aFailedCopyChangesNothingAndLeavesNoHalfBackup()"
        failed = self.batch(1, split(RELIABILITY, storage, restore))["reliability"]
        self.assertEqual((failed["status"], failed["failed_tests"]), ("fail", [storage]))
        self.assertEqual(failed["score"]["status"], "pass")
        drive = "aDownloadThatDoesNotMatchLeavesNothingBehind()"
        absent = dict(RELIABILITY)
        del absent[drive]
        result = self.batch(0, split(absent, marks=restore), ["onboarding", "reliability"])
        self.assertEqual(result["reliability"]["missing_or_wrong_count"], [drive])
        self.assertEqual(result["reliability"]["status"], "inconclusive")
        self.assertEqual(result["onboarding"]["status"], "inconclusive")
        storage_tests = {k: v for k, v in RELIABILITY.items() if cases.IDS[k].startswith("RecallStorageTests.")}
        rest = {k: v for k, v in RELIABILITY.items() if k not in storage_tests}
        first, *later = sorted(storage_tests)
        repeated = log({first: 1}) + log({k: 1 for k in later}) + RESTORE + "\n" + split(rest)
        kit = next(k for k in rest if cases.IDS[k].startswith("RecallKitTests.") and rest[k] == 1)
        mixed = log({**storage_tests, kit: 1}) + RESTORE + "\n" + split({k: v for k, v in rest.items() if k != kit})
        for wrong, code in ((repeated, 0), (mixed, 0), (text + log({"alpha()": 1}), 0),
                            (split(RELIABILITY, storage, restore), 0),
                            (text.replace("passed after 0.1", "failed after 0.1", 1), 1),
                            (text.replace("Test run with 8 tests", "Test run with 7 tests"), 0),
                            (text[:text.rindex("Test run with")], 0),
                            (text.replace(f"✔ Test {storage} passed after 0.003 seconds.\n", ""), 0),
                            (text.replace("◇ Test run started.", "◇ Test run started.\n◇ Test run started.", 2), 0)):
            with self.subTest(wrong=wrong[-60:]):
                result = self.batch(code, wrong)["reliability"]
                self.assertEqual(result["status"], "inconclusive")
                self.assertNotIn("score", result)
        sample = {"alpha()": 1, "beta()": 1}
        self.assertEqual(len(evidence.swift_results(0, log(sample), sample)), 2)
        with self.assertRaises(evidence.Inconclusive):
            evidence.swift_results(0, log({"alpha()": 1}) + log({"beta()": 1}), sample)
        moved = split(RELIABILITY, marks={"RecallKitTests": RESTORE + "\n"})
        result = self.batch(0, moved)["reliability"]
        self.assertEqual((result["status"], result["score"]["status"]), ("inconclusive", "inconclusive"))

    def test_wrong_source_cannot_receive_a_product_verdict(self):
        def simulate(selected, report, temp):
            report["labs"]["search"] = {"status": "fail", "failed_tests": ["syntheticSearchMemory()"]}

        with patch.object(labs, "execute", side_effect=simulate), \
                patch.object(labs, "snapshot", side_effect=[SOURCE, dict(SOURCE, clean=False)]):
            result = labs.run("search")
        self.assertEqual(result["status"], "inconclusive")
        self.assertFalse(result["source_verified"])
        self.assertEqual(result["labs"]["search"]["unverified_status"], "fail")
        self.assertEqual(result["labs"]["search"]["status"], "inconclusive")
        self.assertEqual(result["labs"]["search"]["failed_tests"], ["syntheticSearchMemory()"])

    def test_clean_source_and_cleanup(self):
        paths = []

        def simulate(selected, report, temp):
            paths.append(temp)
            (temp / "generated").write_bytes(b"temporary")
            report["labs"].update({lab: {"status": "pass"} for lab in selected})

        with patch.object(labs, "execute", side_effect=simulate) as work:
            with patch.object(labs, "snapshot", return_value=dict(SOURCE, clean=False)):
                self.assertEqual(labs.run("all")["status"], "inconclusive")
                work.assert_not_called()
            with patch.object(labs, "snapshot", return_value=SOURCE):
                result = labs.run("all")
                self.assertEqual(result["status"], "pass")
                self.assertEqual(set(result["labs"]), set(labs.SOURCES))
            with patch.object(labs, "snapshot", side_effect=[SOURCE, dict(SOURCE, tree="c" * 40)]):
                result = labs.run("all")
                self.assertEqual(result["status"], "inconclusive")
                self.assertFalse(result["source_verified"])
                self.assertTrue(all(row["status"] == "inconclusive" for row in result["labs"].values()))
        self.assertTrue(all(not p.exists() for p in paths))

    def test_missing_dependency_does_not_run_an_unfiltered_command(self):
        with patch.object(labs, "snapshot", return_value=SOURCE), \
                patch.object(labs, "SOURCES", {"meeting": ("absent.fixture",)}), \
                patch.object(labs, "invoke") as child:
            result = labs.run("meeting")
            child.assert_not_called()
        self.assertEqual(result["labs"]["meeting"]["status"], "inconclusive")

    def test_bounded_child_and_controlled_environment(self):
        command = [sys.executable, "-IB", "-c", "print('a' * 500)"]
        with patch.object(labs, "LIMIT", 128), self.assertRaises(evidence.Inconclusive):
            labs.invoke(command, labs.BASE_ENV, 5)
        with tempfile.TemporaryDirectory() as temp, patch.dict(os.environ, RECALL_SECRET="hidden"), \
                patch.object(labs, "invoke", return_value=(0, "/private/var/folders/example/T/")):
            prefix, env = labs.offline(Path(temp))
        self.assertNotIn("RECALL_SECRET", env)
        self.assertEqual(env["HOME"], temp)
        self.assertIn("deny network-outbound", prefix[-1])
        self.assertIn("deny device-camera device-microphone", prefix[-1])


if __name__ == "__main__":
    unittest.main()
