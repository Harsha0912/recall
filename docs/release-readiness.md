# Review an upgrade evidence bundle

Run from the repository root with a private folder of aggregate JSON reports. Get the SHA-256 of the approved review from the reviewer independently of the evidence folder. Confirm the pair still matches the proposed installation. An optional public Plane workspace slug adds ticket links to the private report. Omit it before sharing a report outside that workspace.

```sh
python3 -IB scripts/release_readiness.py "$EVIDENCE" --review-sha256 "$REVIEW_SHA256" --plane-workspace "$WORKSPACE"
python3 -IB scripts/test_release_readiness.py
```

Exit 0 means the supplied evidence meets the review criteria. Exit 1 means hold. `failures` lists the exact causes found in the order to work on them, and `next` lists the actions in the same order. Fixing one cause can reveal others it was hiding. Without an independent pin, or with a pin that does not match `review.json`, the command still checks the reports and trial and holds. It never updates, contacts Plane, reads recordings or verifies a signature. The review pin binds an attestation. It cannot establish the truth of that attestation, detect a superseded review by itself or establish which files are installed. Require a fresh independent review when the target, evidence or installed baseline changes.

## Four required files

- `baseline.json` and `candidate.json` are original clean full [offline reports](synthetic-workday.md) from RECAL-153. The command reruns [RECAL-154 comparison](offline-comparison.md) from these bytes. Each client and split needs 90% first, 95% within five, zero unsafe, stale and duplicate results, and every negative empty. A rank loss can hold even above target. Existing audio, resource, privacy and token gates apply. The history schema target remains advisory.
- `review.json` has exactly `pair`, `changes`, `since`, `expires` and `reports`. The pair has `baseline` and `candidate`, each with distinct lowercase hex `revision` (40), `artifact_sha256` (64, exact signed distribution archive) and `cdhash` (40, installed code for the tested architecture). Use the same artifact definition on both sides. Changes is a nonempty unique list drawn from audio, capture, mcp, other, privacy, search, storage, ui and update.
- In that review, `reports` maps baseline, candidate and trial to objects with `sha256` of the exact file and `measured` time. The reviewer attests actual run times because the original offline reports lack timestamps. Use integer Unix seconds. All measurements must fall within the approved interval from `since` inclusive to `expires` exclusive and cannot be in the future. The review must still be current.
- `trial.json` is a provisional RECAL-155 attestation. It repeats the exact `pair` and trial `measured` time, specifies `path` as `upgrade` or `verification_only`, and supplies `checks`. Every key in `release_readiness.CHECKS` must be present with string value `pass`. These cover both signatures, call deferral, actual upgrade, prior history and benchmark segments, new screen and both audio streams, search and MCP, exclusions, deletion, resources and compatible tested rollback. Any other path, skipped check, failure or missing measurement holds. A marked trial cannot be relabeled as an upgrade. Use independent verification of signatures and observed identities. This schema summarizes reviewed evidence and does not parse device logs.

The generated example in `scripts/test_release_readiness.py` uses fictional hashes and synthetic checks. To reproduce both decisions without a device, run the test command above. To demonstrate missing evidence, run the report against an empty temporary folder. Keep outputs private. No raw logs, issue titles, hostnames or file paths are needed in the inputs.

## Recovery

A ready report confers no permission to install. On a separately authorized run, defer during calls or uncertain activity. Preserve the verified previous bundle, history and active benchmark segments. After launch recheck history and segment continuity, fresh capture, search and MCP. On failure stop further rollout, preserve the journal and verify identities and rollback compatibility. Use the reviewed recovery procedure only once the affected process is confirmed stopped. Verify the restored baseline and its history. If state is ambiguous, keep the hold and escalate without deleting data or resetting the journal. See [signed review and recovery](decisions/2026-12-13-assess-signed-release-reviews-offline.md).

## Prepare a bundle before review

Run `python3 -IB scripts/release_readiness.py "$EVIDENCE"` once the reports and trial exist. Without a pin it checks both reports, the comparison and every trial check. Any `review.json` present is checked against the current files and times. Fix every listed cause before asking for a review, since each changed file needs a fresh one. A bundle that is complete except for the pin holds with only `review.unpinned`. The output omits the review digest, pair, measured times and authoritative blocks until the pin matches. Never pin the folder's own review digest.

A complete comparable pair of distinct revisions adds a non-authoritative diagnostic with existing retrieval failure counts and first and top-five counts by split and client. The existing count measures shared failing checks, not unique questions. The diagnostic omits question IDs, text and revision claims. Missing, invalid or incompatible reports omit it. Even a passing diagnostic leaves the upgrade on hold.
