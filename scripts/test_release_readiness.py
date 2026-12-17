import copy
import hashlib
import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import release_readiness as gate
from test_compare_offline import report


def save(folder, name, value):
    raw = json.dumps(value, sort_keys=True).encode()
    (folder / (name + ".json")).write_bytes(raw)
    return hashlib.sha256(raw).hexdigest()


def fixture(now):
    data = {role: report() for role in gate.ROLES}
    data["candidate"]["revision"] = "c" * 40
    pair = {role: dict(revision=data[role]["revision"], artifact_sha256=d * 64, cdhash=h * 40)
            for role, d, h in zip(gate.ROLES, "12", "34")}
    data["trial"] = dict(pair=json.loads(json.dumps(pair)), measured=now, path="upgrade",
                         checks=dict.fromkeys(gate.CHECKS, "pass"))
    review = dict(pair=pair, changes=["audio", "mcp"], since=now - 30, expires=now + 30,
                  reports={k: dict(measured=now) for k in data})
    return data, review


def bundle(folder, data, review):
    for key, obj in data.items():
        review["reports"][key]["sha256"] = save(folder, key, obj)
    return save(folder, "review", review)


class Readiness(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.folder = Path(temp.name)
        self.data, self.review = fixture(100)

    def assess(self, now=100):
        pin = bundle(self.folder, self.data, self.review)
        return gate.assess(self.folder, pin, now, "fixture")

    def test_ready_is_advisory(self):
        result = self.assess()
        self.assertEqual(result["failures"], [])
        self.assertEqual(result["status"], "ready")
        self.assertFalse(result["upgrade_authorized"])
        self.assertEqual(len(result["tickets"]), 5)
        self.assertEqual(result["offline"]["retrieval"]["held"]["mcp"]["top_after"]["1"], 6)

    def test_required_evidence(self):
        self.assertEqual(gate.assess(self.folder, None, 100)["status"], "hold")
        for key in gate.CHECKS:
            for state in ("fail", "skip", True, None):
                with self.subTest(key=key, state=state):
                    checks = self.data["trial"]["checks"]
                    if state is None:
                        del checks[key]
                    else:
                        checks[key] = state
                    self.assertEqual(self.assess()["status"], "hold")
                    checks[key] = "pass"

    def test_stale_future_and_expired(self):
        for now in (99, 130):
            self.assertEqual(self.assess(now)["status"], "hold")
        self.review["reports"]["baseline"]["measured"] = 69
        self.assertIn("baseline.outside_window", self.assess()["failures"])

    def test_substitution(self):
        pin = bundle(self.folder, self.data, self.review)
        self.assertEqual(gate.assess(self.folder, "0"*64, 100)["status"], "hold")
        for key in gate.EVIDENCE:
            path = self.folder / (key + ".json")
            original = path.read_bytes()
            for payload in (original + b" ", b'{"x":1,"x":2}', b'[]', b'{"x":NaN}', b"x"*1000001):
                path.write_bytes(payload)
                self.assertEqual(gate.assess(self.folder, pin, 100)["status"], "hold")
            path.unlink()
            self.assertEqual(gate.assess(self.folder, pin, 100)["status"], "hold")
            path.write_bytes(original)

    def test_pair(self):
        for role in gate.ROLES:
            for key, value in self.review["pair"][role].items():
                item = self.data["trial"]["pair"][role]
                item[key] = "f"*len(value)
                self.assertIn("trial.identity_mismatch", self.assess()["failures"])
                item[key] = value
            self.data[role]["revision"] = "f"*40
            self.assertIn(role + ".revision_mismatch", self.assess()["failures"])
            self.data[role]["revision"] = self.review["pair"][role]["revision"]

    def test_verification_only(self):
        self.data["trial"]["path"] = "verification_only"
        self.assertIn("trial.upgrade_unproven", self.assess()["failures"])

    def test_offline_regression(self):
        row = self.data["candidate"]["base"]["panel"]
        row["ranks"]["q00"] = 2
        row["top"]["1"] -= 1
        self.assertIn("offline.hold", self.assess()["failures"])
        row["unsafe"] = 1
        self.assertIn("candidate.contradictory_score", self.assess()["failures"])

    def test_unpinned_diagnostic(self):
        for role in gate.ROLES:
            data = self.data[role]
            data.update(status="fail", failure="score_failed", note="private-marker")
            row = data["held"]["panel"]
            row["ranks"]["q16"] = 2
            row["top"]["1"] -= 1
            row["retrieval_pass"] = data["held"]["retrieval_pass"] = False
            save(self.folder, role, data)
        result = gate.assess(self.folder, None, 100)
        self.assertEqual(result["status"], "hold")
        diag = result["diagnostic"]
        self.assertFalse(diag["authoritative"])
        self.assertEqual(diag["existing_retrieval_failures"], 1)
        self.assertEqual(diag["retrieval"]["held"]["panel"]["candidate"]["first"], 5)
        for value in ("private-marker", "q16", "a" * 40):
            self.assertNotIn(value, json.dumps(result))

    def test_untrusted_pair_boundaries(self):
        bundle(self.folder, self.data, self.review)
        result = gate.assess(self.folder, "0" * 64, 100)
        self.assertEqual(result["diagnostic"]["comparison"], "pass")
        self.assertEqual(result["status"], "hold")
        for case in ("missing", "invalid", "same", "mismatch"):
            data = copy.deepcopy(self.data["candidate"])
            if case == "same":
                data["revision"] = self.data["baseline"]["revision"]
            if case == "mismatch":
                data["fixture_sha256"]["held"] = "d" * 64
            save(self.folder, "candidate", {} if case == "invalid" else data)
            if case == "missing":
                (self.folder / "candidate.json").unlink()
            result = gate.assess(self.folder, None, 100)
            self.assertNotIn("diagnostic", result)
            self.assertEqual(result["status"], "hold")

    def test_unpinned_bundle_names_every_cause_in_work_order(self):
        trial = self.data["trial"]
        trial.update(path="verification_only")
        trial["checks"]["call_deferral"] = "fail"
        del trial["checks"]["rollback_restored"]
        self.data["baseline"]["dirty"] = True
        self.data["candidate"]["fixture_sha256"]["held"] = "d" * 64
        for name in gate.EVIDENCE:
            save(self.folder, name, self.data[name])
        result = gate.assess(self.folder, None, 100)
        self.assertEqual(result["status"], "hold")
        self.assertEqual(result["failures"], [
            "baseline.need_clean_full_reports", "trial.upgrade_unproven", "trial.call_deferral.not_passed",
            "trial.rollback_restored.missing", "review.missing_or_invalid", "review.unpinned",
        ])
        self.assertEqual(result["next"], [
            gate.STEPS["baseline.need_clean_full_reports"], gate.STEPS["trial.upgrade_unproven"],
            "Repeat the upgrade trial until it records pass for call_deferral, rollback_restored.",
            gate.STEPS["review.missing_or_invalid"], gate.STEPS["review.unpinned"],
        ])
        self.data["baseline"]["dirty"] = False
        save(self.folder, "baseline", self.data["baseline"])
        self.assertIn("offline.fixture_mismatch", gate.assess(self.folder, None, 100)["failures"])

    def test_complete_unpinned_bundle_still_holds(self):
        bundle(self.folder, self.data, self.review)
        result = gate.assess(self.folder, None, 100)
        self.assertEqual((result["status"], result["failures"]), ("hold", ["review.unpinned"]))
        self.assertFalse(result["upgrade_authorized"])
        self.assertEqual(result["next"], [gate.STEPS["review.unpinned"]])
        self.assertEqual(set(result["sha256"]), set(gate.EVIDENCE))
        for key in ("pair", "offline", "trial", "measured"):
            self.assertNotIn(key, result)

    def test_unpinned_review_is_checked_against_the_files(self):
        pin = bundle(self.folder, self.data, self.review)
        for measured in (110, 90):
            self.data["trial"]["measured"] = measured
            save(self.folder, "trial", self.data["trial"])
            result = gate.assess(self.folder, None, 100)
            self.assertEqual(result["failures"],
                             ["trial.digest_mismatch", "trial.measured_mismatch", "review.unpinned"])
        result = gate.assess(self.folder, pin[::-1], 100)
        self.assertEqual(result["failures"], ["review.pin_mismatch"])
        self.assertNotIn("review", result["sha256"])
        result = gate.assess(self.folder, pin, 100)
        self.assertEqual(result["failures"], ["trial.digest_mismatch", "trial.measured_mismatch"])
        self.assertNotIn("trial", result)
        self.assertIn("offline", result)
        self.data["candidate"]["timings_s"]["total"] = 11
        save(self.folder, "candidate", self.data["candidate"])
        result = gate.assess(self.folder, pin, 100)
        self.assertNotIn("offline", result)
        self.assertFalse(result["diagnostic"]["authoritative"])
        (self.folder / "review.json").unlink()
        self.assertEqual(gate.assess(self.folder, pin, 100)["failures"][-1], "review.missing_or_invalid")

    def test_same_revision_is_named_before_review(self):
        self.data["candidate"]["revision"] = self.data["baseline"]["revision"]
        for role in gate.EVIDENCE:
            save(self.folder, role, self.data[role])
        self.assertEqual(gate.assess(self.folder, None, 100)["failures"],
                         ["offline.same_revision", "review.missing_or_invalid", "review.unpinned"])

    def test_every_hold_names_a_next_step(self):
        self.assertEqual(gate.assess(self.folder, None, 100)["next"], [
            gate.STEPS["baseline.missing_or_invalid"], gate.STEPS["candidate.missing_or_invalid"],
            gate.STEPS["trial.missing_or_invalid"], gate.STEPS["review.missing_or_invalid"],
            gate.STEPS["review.unpinned"],
        ])
        bundle(self.folder, self.data, self.review)
        result = gate.assess(self.folder, None, 100, "Not A Slug")
        self.assertEqual(result["next"][0], gate.STEPS["invalid_workspace"])
        for trial in ({}, dict(self.data["trial"], measured="100"),
                      dict(self.data["trial"], checks=dict(self.data["trial"]["checks"], extra="pass"))):
            with self.subTest(trial=sorted(trial)):
                self.review["reports"]["trial"]["sha256"] = save(self.folder, "trial", trial)
                result = gate.assess(self.folder, save(self.folder, "review", self.review), 100)
                self.assertEqual(result["failures"], ["trial.invalid"])
                self.assertEqual(result["next"], [gate.STEPS["trial.invalid"]])
        row = self.data["candidate"]["base"]["panel"]
        row["ranks"]["q00"] = 2
        row["top"]["1"] -= 1
        result = self.assess()
        self.assertEqual(result["next"], result["offline"]["next_tests"])

    def test_private_strings(self):
        self.review["changes"] = ["private-marker"]
        result = self.assess()
        self.assertIn("review.invalid", result["failures"])
        self.assertNotIn("private-marker", json.dumps(result))


if __name__ == "__main__":
    unittest.main()
