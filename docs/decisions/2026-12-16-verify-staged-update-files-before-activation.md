# Verify staged update files while Recall keeps recording

A build can check a reviewed local update in the background. This lets
Settings report the running revision, a different revision on disk, or
the time it last verified a candidate. File verification grants no right
to close the recorder, exchange apps or restart anything.

## Enroll one release channel

Leave all three build inputs unset to keep existing behavior. The first
enrolled build needs a separate attended installation. Before signing,
`scripts/lib/build-identity.sh` stamps these public inputs into a clean
shipping build with a signing identity selected.

| Build input | Signed bundle field | Meaning |
| --- | --- | --- |
| `RECALL_UPDATE_CHANNEL` | `RecallUpdateChannel` | Stable channel name, at most 64 ASCII characters |
| `RECALL_UPDATE_REVIEW_KEY` | `RecallUpdateReviewKey` | Canonical Base64 of the independent reviewer's 32-byte Ed25519 public key |
| `RECALL_UPDATE_SEQUENCE` | `RecallUpdateSequence` | Positive decimal UInt64 in increasing release order |

The key and channel must stay the same across an update. A signed review
must match both bundle sequences. Changing the trust root requires a new
attended decision. Verification builds and ad hoc CI builds cannot enroll.

## Deliver a reviewed pair

A release producer must prepare a private `pending-update` directory in
Recall's data directory. Place the signed candidate at `Alternate.app`
and the canonical `UpdateAssessment.SignedReview.encodedForStaging()`
bytes at `review.json`. Keep the directory and review owned by the user
with modes 0700 and 0600 respectively. Make the pair visible together
and never overwrite an existing stage. It may hold a rollback copy.
The [signed review contract](2026-12-13-assess-signed-release-reviews-offline.md)
binds both complete builds, channel, order and expiry.

`LocalUpdateMonitor` uses the app's existing housekeeping cycle and one
background check at a time. An empty stage costs a small local check
about once a minute. An invalid result backs off for five minutes.
Verified files get a fresh check after fifteen minutes or at expiry,
whichever comes first. Opening General or choosing **Check for Local
Updates** rechecks without waiting. `StagedUpdatePreview` and
`UpdateDelivery` share the stage reader and identity checks.

An earlier check can go stale, including after a rollback. Only the
supervisor can check the current release history, original launch,
benchmark boundary, pause, calls and safe capture. It must verify the
pair again before acting. A failed release consumes its sequence.
Keep the prior bundle and both capture intervals until recovery or
fresh capture, Search and MCP health checks establish the outcome.

See `scripts/test-build-identity.sh`, `StagedUpdatePreviewTests`,
`LocalUpdateMonitorTests` and `StagedUpdateLifecycleTests`. The last
suite exchanges disposable directories and simulates signing identity,
time, launches and health. Shipping a producer and an independently
supervised installer still requires a signed rehearsal.
