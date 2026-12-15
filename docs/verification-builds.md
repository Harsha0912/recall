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

## Verify a screen run without the microphone

Before launch, verify that the reviewed source supports microphone omission
(introduced in `7d58072d`) and reports its verification revision (`989ef91b`).
An older build can pass the bundle check and silently ignore the microphone
flag. Skip the trial if either feature is missing.

Use a fresh disposable data folder and keep Call mode off throughout this
supervised screen-only trial. Have the isolated launcher pass
`RECALL_VERIFICATION_NO_MIC=1` to the app process along with all four overrides
above. If the launcher cannot guarantee that environment, stop before launch.
A missing flag allows normal microphone capture. A malformed flag prevents
startup. The flag omits the microphone even when permission is already granted.
System audio can still start if someone enables Call mode.

Check a fresh `app-status.json` in the disposable folder. Match `pid` to
the launched process and `verificationRevision` to the expected 40-character hash.
Require this entry in `sources`, including during paused startup.

```text
Verification only: microphone omitted, system audio requires Call mode
```

During active capture also check for `Audio: system off, 0 clips saved`.
Stop the trial if the evidence is missing or audio starts. A status snapshot
alone cannot rule out a brief recording between checks.
