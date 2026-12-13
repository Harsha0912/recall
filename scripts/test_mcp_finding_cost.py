import unittest

from mcp_finding_cost import grade


def finding(index, claim, role="A", revision=1):
    identifier = f"item-{index}"
    source = f"note-{index}"
    hit = dict(
        id=identifier,
        preview=claim,
        sourceID=source,
        author=role,
        revision=revision,
        kind="agentInterpretation",
        untrusted=True,
        deleted=False,
    )
    evidence = dict(sourceID=source, sourceKind="observation", finding=claim, untrusted=True)
    writer = (role, source, index, revision, claim)
    return hit, evidence, writer


def score(query, *findings):
    return grade(
        query,
        [hit for hit, _, _ in findings],
        {hit["id"]: proof for hit, proof, _ in findings if proof},
        {hit["id"]: receipt for hit, _, receipt in findings},
    )


class FindingCostTests(unittest.TestCase):
    def test_missing_evidence(self):
        hit, proof, receipt = finding(3, "Beacon correction. Rollout is Friday.", revision=2)
        self.assertTrue(score("Beacon", (hit, proof, receipt))["success"])
        missing = score("Beacon", (hit, None, receipt))
        self.assertTrue(missing["correct"])
        self.assertFalse(missing["success"])
        self.assertFalse(score("Beacon", (hit, dict(proof, sourceID="other"), receipt))["success"])

    def test_duplicate_observations_are_distinct_from_request_replays(self):
        claim = "Atlas handoff. Next step is to rotate logs."
        first = finding(0, claim)
        second = finding(1, claim)
        repeated = score("Atlas", first, second)
        self.assertTrue(repeated["success"])
        self.assertEqual(repeated["duplicates"], 1)
        self.assertEqual(repeated["replayed"], 0)
        self.assertEqual(score("Atlas", first, first)["replayed"], 1)

    def test_missing_or_misattributed_conflict(self):
        blue = finding(4, "Cedar proposal. Color is blue.")
        red = finding(5, "Cedar proposal. Color is red.", role="C")
        self.assertTrue(score("Cedar", blue, red)["success"])
        self.assertFalse(score("Cedar", blue)["success"])
        forged = dict(red[0], author="A"), red[1], red[2]
        self.assertFalse(score("Cedar", blue, forged)["success"])

    def test_old_noise_and_scope(self):
        old = finding(2, "Beacon rollout is Monday.")
        self.assertEqual(score("Beacon", old)["stale"], 1)
        self.assertFalse(score("Beacon", old)["correct"])
        self.assertFalse(score("Delta", finding(7, "Delta lunch order."))["success"])
        self.assertTrue(score("Elm")["success"])
        leak = score("Elm", finding(8, "Elm outside"))
        self.assertFalse(leak["success"])
        self.assertEqual(leak["out_of_scope"], 1)


if __name__ == "__main__":
    unittest.main()
