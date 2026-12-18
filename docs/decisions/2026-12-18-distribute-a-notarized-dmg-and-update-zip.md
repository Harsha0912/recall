# Distribute a notarized disk image and an update zip from one signed build

A public download must open on a fresh Apple Silicon Mac without a Gatekeeper warning beyond the usual first-open question, and must keep the same code identity from one release to the next. macOS ties Keychain access and privacy permissions to the designated requirement, and Sparkle checks that an update is signed by the same team.

`scripts/distribute.py release` takes the `Recall.app` that `scripts/build-app.sh` signed with a Developer ID Application certificate and never changes it. By default every item in it must already carry that signature, the hardened runtime and a secure timestamp, as a shipping build does. The release copies the bundle to a private folder and ships those exact signatures, so the app's cdhash stays the one that was reviewed. `--cdhash` pins it to the reviewed value.

A Developer ID build without timestamps is refused unless `--resign` is passed. Then the copy is re-signed from the inside out with the same certificate, found from the input's own certificate hash, with the hardened runtime and a secure timestamp, keeping each item's identifier, entitlements, requirements and flags. The release checks that every designated requirement, identifier, team, entitlement set and flag set is unchanged. The cdhash changes, so such a release is not byte for byte the reviewed build. There is no ad hoc or Apple Development fallback in either mode.

`--previous` compares the new build with the last release's `release.json`: same team and designated requirement, a higher `CFBundleVersion` and a new revision.

The copy is notarized and stapled first, so the app carries its own ticket and opens offline after it leaves the disk image. The disk image holds that app and a link to Applications, is signed with the same certificate, and is notarized and stapled on its own. A second zip of the stapled app is the Sparkle update archive. It sits alone in `updates/` so that `scripts/make-appcast.sh` finds one archive per version, and Sparkle's EdDSA signature never changes its bytes. `SHA256SUMS` and `release.json` list both files.

The disk image is UDZO with an HFS+ volume. Both open on every macOS that Recall supports and need no extra tooling. It has no custom background or icon layout, because that needs Finder scripting, which a headless release step should not drive.

Nothing reaches the output folder until the final files pass the same checks that `distribute.py verify` runs: checksums, strict signature checks, Apple's notarization check, Gatekeeper's assessment, stapled tickets, and a read-only mount that proves the disk image and the update zip hold the same app. The folder appears by a single rename.

The release refuses verification-only builds, attended update-channel builds, builds without a clean source revision or schema stamp, code without arm64, code that needs a newer macOS than `LSMinimumSystemVersion`, a missing or unsafe update feed (see `2026-12-18-public-downloads-require-the-signed-update-feed.md`), an embedded Google client unless `--publish-drive-client` is passed, and any file that contains the builder's home folder path. Build releases from a clean checkout outside the home folder.

The script is standard-library Python run with `/usr/bin/python3 -IB`, so it works with the system Python and runs no code from the build folder. Credentials stay in the release Mac's Keychain: `codesign` finds the identity from the input's own certificate hash, and `notarytool` uses an existing keychain profile. The script reads neither.

See `docs/distribution.md`, `scripts/distribute.py` and `scripts/test_distribute.py`.
