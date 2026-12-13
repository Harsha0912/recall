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

Require both tests to pass and one `STAGED_UPDATE_V1` record. A skipped test
provides no evidence. The inspection reads all four bundles without launching
or changing them. It checks compatibility, including retention of existing
features, and requires both controls to fail signature verification. Both
triggers must report `unreviewed`. Release approval and release order require
independent review. The fixture owner handles cleanup.
