# Distributing Recall

No signed download has been published yet. Until the first release, install Recall from source as the README describes.

A release is four files:

| File | For |
|---|---|
| `Recall-<version>.dmg` | People. Open it and drag Recall to Applications. Signed, notarized and stapled. |
| `updates/Recall-<version>.zip` | Sparkle updates. The same stapled app as in the disk image. |
| `SHA256SUMS` | SHA-256 of both archives, in `shasum -a 256` format. |
| `release.json` | Version, build, revision, schema, minimum macOS, architectures, team, designated requirement, cdhash, sizes and checksums. |

Recall runs on Apple Silicon Macs with macOS 14 or newer. The release step refuses any code that has no arm64 slice or that needs a newer macOS than the app's `LSMinimumSystemVersion`.

## Make a release

You need a Developer ID Application certificate in your Keychain, a notarytool keychain profile made once with Apple's `xcrun notarytool store-credentials`, and the base64 EdDSA public key of the update feed's signing key (`SUPublicEDKey`). The scripts never read the certificate, the profile or the private signing key.

Every public build must carry the signed update feed. The release refuses a build without it, so nobody can publish a download that can never update itself.

Every signed release ships schema 10. Sparkle installs a release on its own once the person opts in, and people can skip releases, so every signed release must open the same database. `preflight`, `release`, `verify` and `make-appcast.sh` refuse any other `RecallSchemaVersion`. A new schema needs a reviewed update migration before these checks change. Source and ad hoc builds are not affected.

1. Check out the reviewed commit in a clean folder outside your home folder, so that no build path from your home folder ends up in the binaries. The release step refuses a bundle that contains your home folder path.
2. Build it in shipping mode with your Developer ID identity, so every item gets a secure timestamp and the update feed keys.

   ```sh
   RECALL_SHIPPING=1 RECALL_SIGN_IDENTITY="Developer ID Application: …" \
       RECALL_FEED_PUBLIC_KEY="<SUPublicEDKey>" scripts/build-app.sh
   ```

   Only shipping mode, opted into with `RECALL_SHIPPING=1`, adds the feed. A build without it, an ad hoc build or an Apple Development build is refused in the next step.

3. Check the build. This reads the bundle and its signatures only:

   ```sh
   /usr/bin/python3 -IB scripts/distribute.py preflight --app build/Recall.app --revision "$(git rev-parse HEAD)"
   ```

4. Release it into a new folder:

   ```sh
   /usr/bin/python3 -IB scripts/distribute.py release --app build/Recall.app \
       --revision "$(git rev-parse HEAD)" --notary-profile <profile> --out <new folder> \
       --previous <last release>/release.json [--cdhash <reviewed cdhash>] [--publish-drive-client]
   ```

   `--previous` takes the last published release folder or its `release.json`. The release stops unless the team, designated requirement and schema match it, and both the build number and the version are higher. Use `--first-release` instead only for the very first signed release. It skips no other check. The release stops before any work if you pass neither or both.

   `--cdhash` stops the release unless the build is the one that was reviewed.

   A Developer ID build without secure timestamps is refused. `--resign` re-signs a copy with the same certificate and a timestamp instead, and checks that every designated requirement stays the same. The shipped cdhash then differs from the build's.

The release never changes `build/Recall.app`. It copies it, notarizes and staples the copy, builds and signs the disk image, notarizes and staples that, zips the app for updates, and writes the checksums and `release.json`. Then it checks everything again and only then moves the folder into place. Apple's notary results stay in a private temporary folder whose path it prints. They are not part of the release.

5. Make the signed update feed in a folder outside the release folder:

   ```sh
   scripts/make-appcast.sh --release <folder> --tag <tag> \
       --public-key <SUPublicEDKey> --sparkle-bin <Sparkle bin folder> --out <new folder> \
       --previous <last release>/release.json
   ```

   Pass the same `--previous` as in step 4, or `--first-release` for the very first signed release. Before Sparkle runs, the script checks the folder against `release.json` and the previous release with `scripts/distribute.py sequence`. It then checks that the app in the update archive has the build, version and schema 10 from `release.json`. This check needs no credentials or network:

   ```sh
   /usr/bin/python3 -IB scripts/distribute.py sequence <folder> --previous <last release>/release.json
   ```

   Do not run `generate_appcast` on `<folder>/updates`, and do not re-zip or change the archives. Either one breaks the published checksums or makes `verify` refuse the folder.

To check a release folder again, for example after copying it to the download host:

```sh
/usr/bin/python3 -IB scripts/distribute.py verify <folder>
```

This needs no credentials. It mounts the disk image read-only and hidden, and asks Apple whether the app's notarization ticket is valid, so it needs the network.

## What leaves the Mac

- Notarization uploads the app and the disk image to Apple. That includes everything in the bundle, such as a Google Drive client ID and secret if the build has one. The release stops unless you pass `--publish-drive-client` for such a build, because publishing the download publishes them too.
- The release refuses verification-only builds, attended update-channel builds and bundles that contain the builder's home folder path.
- The release refuses a build whose update settings could check or install on their own. Update checks stay off until the person opts in from Recall.
- Nothing else is sent. The release writes no logs or local paths into the public files.

## Install from the download

1. When a release is published, download `Recall-<version>.dmg` from the release page. To check it, run `shasum -a 256 Recall-<version>.dmg` in Terminal and compare the result with the line in `SHA256SUMS`.
2. Open the disk image and drag **Recall** onto **Applications**. If you cannot write to Applications, drag it to the Applications folder in your home folder instead.
3. Eject the disk image. Do not run Recall from the disk image: macOS runs it from a temporary read-only location, and Start at login and updates need it in an Applications folder.
4. Open Recall from Applications. macOS asks once whether to open an app downloaded from the internet. Choose **Open**. The first time, macOS checks the app with Apple. The ticket is stapled to the app, so this also works offline.
5. Recall is a menu bar app with no Dock icon. A welcome window walks through Screen Recording, Accessibility and Microphone. Recall stays paused until you click **Start recording**.
6. To use the `recall` command, link it onto your PATH:

   ```sh
   mkdir -p ~/.local/bin
   ln -s /Applications/Recall.app/Contents/MacOS/recall ~/.local/bin/recall
   ```

   Use `~/Applications/Recall.app` in that line if you put Recall in your home folder's Applications. Add `~/.local/bin` to your PATH if `recall status` is not found.

To upgrade by hand, quit Recall from its menu first, then drag the new version onto Applications and choose **Replace**. If you built Recall yourself before, the download is signed with a different certificate. macOS then asks for the three permissions again, and the Keychain asks once before Recall can open your existing history.

## Limits

- The disk image has no custom background or icon layout.
- `verify` needs the network for Apple's notarization check.
- Intel Macs are not supported, even when a bundled framework carries an Intel slice.
