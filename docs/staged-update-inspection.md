# Inspect signed update fixtures offline

Use a macOS checkout with cached dependencies. Start with two disposable,
independently signed test builds at distinct revisions. Use the same signing
team and compatible permissions. Keep the staging directory private and
unchanged during the test. Never use installed apps or links to them.

```sh
token=$(uuidgen)
stage="$(getconf DARWIN_USER_TEMP_DIR)update-inspection-$token"
mkdir -m 700 "$stage"
```

Prepare four separate bundles in that directory. Preserve file modes,
ownership and framework symlinks. Do not use hard links.

- `Installed.app` is the earlier test build.
- `Candidate.app` is the proposed test build.
- `MissingSeal.app` is a copy of the candidate without
  `Contents/_CodeSignature/CodeResources`. Keep its parent directory.
- `TamperedCLI.app` is another copy of the intact candidate. XOR the byte at
  zero-based offset 4096 in `Contents/MacOS/recall` with 1. Change nothing else.

Do not sign the controls again. Run in the same shell.

```sh
RECALL_UPDATE_INSPECTION="$token" taskpolicy -b nice -n 10 swift test -j 6 \
  --skip-update --disable-automatic-resolution \
  --filter 'inspectSignedUpdateFixtures|stagedInspectionRejectsPathsAsTokens'
```

Require both named tests to pass and exactly one record each for
`STAGED_UPDATE_V1`, `STAGED_UPDATE_V2` and `STAGED_UPDATE_V3`. A skip, zero selected tests,
missing record or failed test provides no proof. Without the token the
fixture test stays disabled.

V1 reads all four bundles without launching or changing them. It checks
compatibility, including retention of existing features, and requires both
controls to fail signature verification. Both unsigned triggers must report
`unreviewed`.

V2 signs the inspected pair with an ephemeral in-memory fixture key. One
second before the first day ends the result is `baseline`. With the full
24 hours elapsed, a daily check one second early returns `notDue`. A due
daily check is eligible and a manual reservation reaches `stop` in a
disposable encrypted journal. No process is stopped. The test reopens the
journal and uses the installed sequence 1 and reserved sequence 2 to verify
that repeating the review returns `replay`. A paused recorder returns `paused` and
unknown safety returns `uncertain`. Active calls and unsafe capture also
block eligibility. Missing, foreign-key and modified reviews must all return
`unreviewed`.

V3 needs space for two extra bundle copies on a volume supporting atomic
directory exchange. It creates a separate private temporary directory and
reopens encrypted cadence and transaction records between steps. The first
day defers the daily check. At 24 hours a synthetic search failure after
exchange causes rollback. A new fixture review with a higher sequence then
permits a manual update of the same pair. The daily deadline stays fixed.

Expect three atomic exchanges, two retained transitions, an unchanged
synthetic benchmark marker and synthetic gaps of nine and four seconds,
in that order. The rollback revision must match the V1 installed revision
and the manual update revision must match the V1 candidate. The verifier
checks both signed copies before and after exchanges and rechecks the
original pair. No app runs. The clock, launch observations, health checks,
review keys and release order are synthetic. This does not prove live
recovery, production trust or release approval.

The test attempts cleanup on success and failure. Each temporary directory
must be removed before its corresponding evidence record is printed.
The fixture owner handles the original four bundles.
