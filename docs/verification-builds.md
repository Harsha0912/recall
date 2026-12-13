# Verify a disposable app build

Use a clean checkout at the reviewed commit. Confirm the full commit hash
independently before building. Keep the current preflight script available
even when testing an older checkout.

```sh
expected=$(git rev-parse --verify HEAD)
RECALL_VERIFICATION_ONLY=1 taskpolicy -b nice -n 10 bash scripts/build-app.sh
```

Verification builds skip Drive sign-in configuration, including any local client file.
After a successful build, use the trusted preflight against the exact bundle
you will hand to the isolated launcher. Keep the confirmed hash from the
build step. Do not derive it from the artifact.

```sh
bash scripts/check-verification-app.sh build/Recall.app "$expected"
```

Stop on any failure. Require the printed revision to match the reviewed one.
The check requires the signed verification marker, matching lab revision and
a valid Apple-anchored signature. It cannot establish release approval.
An older build script may ignore the opt-in flag. Never launch its ordinary
output as a test copy.

Use only the isolated launcher. Supply `RECALL_TEST_HOOKS=1`, a disposable
`RECALL_KEYCHAIN_SERVICE`, an existing `RECALL_DATA_DIR` and a separate
`RECALL_MODELS_DIR`. Use absolute paths without symlinks. After macOS
Quit & Reopen, a marked copy exits silently if the environment is missing.
Preflight again before relaunching through the isolated launcher.
