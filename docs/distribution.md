# Distributing Recall

## Install from the download

Recall runs on Apple Silicon Macs with macOS 14 or later. You won’t need the App Store, Terminal or Xcode. The app is signed with a Developer ID and notarized by Apple, and it can update itself.

**Already using Recall?** Follow [Upgrade an existing copy](#upgrade-an-existing-copy) instead.

1. Download `Recall.dmg` from the [latest release](https://github.com/Harsha0912/recall/releases/latest). The automatic **Source code** archives are for [building with Xcode](../README.md#build-from-source).
2. Double-click the DMG you just downloaded. An older one in Downloads can have almost the same name. Drag **Recall** onto **Applications** in the window that opens. If you can’t copy it there, use the Applications folder in your home folder. If Finder asks to replace an app, cancel. Wait for the copy to finish.
3. In Finder, eject the Recall disk. Open the Applications folder you used and double-click **Recall**.
4. macOS asks whether you want to open an app downloaded from the internet. Choose **Open**. If macOS says it can’t verify the developer, or reports damage or malware, stop and don’t open it. The download may be damaged or not ours. Delete it and download it again from the link above.
5. Look for **Welcome to Recall** and the Recall icon in the menu bar. Recall has no Dock icon. Choose which permissions to grant. If macOS asks you to **Quit & Reopen** after you allow screen recording, do so.
6. On a fresh install, recording stays paused until you choose **Start recording**. If you choose **Skip for now**, you can choose **Resume Recording** from the Recall menu later.

If you see **Open Recall from Applications**, choose **Close This Copy**. Open the installed copy in Finder, or go back to step 2 if you haven’t copied it yet. The prompt closes only the downloaded copy and leaves your history alone. In newer copies the prompt also says whether to replace the Recall you already have, and in which folder.

## Upgrade an existing copy

RC4 and copies you built yourself can’t update to the signed download on their own. Move by hand once, with these steps. To keep building from source, follow the [source upgrade steps](../README.md#upgrade).

1. In Finder, check **Applications**, then choose **Go → Home** and check the **Applications** folder there too. The source installer normally uses the second one. Installing in a different folder leaves two copies. If both exist or you chose a custom folder, identify the copy you use before continuing. If you built Recall from code newer than the latest release, keep your copy.
2. Choose **Quit Recall** from the Recall menu. If you use AI connections, choose **Quit & Close AI Connections** instead. Wait for running commands to finish. Drag the new copy into the **same folder** as the old one. Choose **Replace** only for the copy you intend to upgrade. After copying, eject the disk and open the installed app.
3. The download has a different signer than RC4 or your own build. macOS asks for your Mac login password so the new copy can read **Recall database key** in your Keychain, and then again for **Recall media key**: choose **Always Allow** both times. You also allow the permissions again: choose **Allow…** next to Accessibility and Screen & System Audio Recording in Recall, even if the switch in System Settings already looks on. That switch can belong to the old copy. For the microphone, use the button next to it. If Recall still says access is missing, turn the switch off and on, then reopen Recall. If you choose **Deny** for the Keychain, nothing is deleted. Quit Recall, open it again and choose **Always Allow**. On macOS 27.3 or later, follow [these steps](first-run.md#2-grant-permissions) for the permissions.
4. If you use the command line or an AI connection, check which copy it opens. The source installer's default link at `~/.local/bin/recall` continues to point at the original location. Keep that location, or update your connections before using a moved copy.

Once a Developer ID signed copy with signed updates is installed, later releases install with **Update Now** in the Recall menu, or with `recall update-now` when you ask your agent to run it.

## Notarized release files

The rest of this guide is for making a release. The release tools require a signed update feed and reject ad hoc builds. A notarized release has four files.

| File | For |
|---|---|
| `Recall-<version>.dmg` | People. Open it and drag Recall to Applications. Signed, notarized and stapled. |
| `updates/Recall-<version>.zip` | Sparkle updates. The same stapled app as in the disk image. |
| `SHA256SUMS` | SHA-256 of both archives, in `shasum -a 256` format. |
| `release.json` | Version, build, revision, schema, minimum macOS, architectures, team, designated requirement, cdhash, sizes and checksums. |

When you publish a release, also upload a copy of the disk image named `Recall.dmg`. Make the copy outside the release folder, because `verify` refuses extra files. Then [one address](https://github.com/Harsha0912/recall/releases/latest/download/Recall.dmg) gives the newest version.

Recall runs on Apple Silicon Macs with macOS 14 or newer. The release step refuses any code that has no arm64 slice or that needs a newer macOS than the app's `LSMinimumSystemVersion`.

## Make a notarized release

You need a Developer ID Application certificate in your Keychain, a notarytool keychain profile made once with Apple's `xcrun notarytool store-credentials`, and the base64 EdDSA public key of the update feed's signing key (`SUPublicEDKey`). The scripts read only the certificate already inside the signed app, to find its SHA-1. They never read the profile or the private signing key.

Every release on this channel ships schema 10. Sparkle installs a release on its own once the person opts in, and people can skip releases, so every signed release must open the same database. `preflight`, `release`, `verify` and `make-appcast.sh` refuse any other `RecallSchemaVersion`. A new schema needs a reviewed update migration before these checks change. Source and ad hoc builds are not affected.

First set the four values in `scripts/release-values.sh`: the version, the oldest macOS, the public update key and whether Google Drive is on. They end up inside the app, so a later change needs a new build and new tests. `RELEASE_DECIDED` stays `no` until all four are final. Until then, and with a missing or made-up update key, a shipping build stops. The version must match `Sources/RecallCore/RecallVersion.swift`, and the build stops if it doesn't. With Google Drive off, a shipping build leaves the Google client out even if this Mac has one. With Google Drive on, it stops before building if the client's ID or secret is missing or damaged. Checking and releasing that app both need `--publish-drive-client`.

1. Check out the reviewed commit in a clean folder outside your home folder, so that no build path from your home folder ends up in the binaries. The release step refuses a bundle that contains your home folder path.
2. Build it in shipping mode with your Developer ID identity, so every item gets a secure timestamp and the update feed keys.

   ```sh
   RECALL_SHIPPING=1 RECALL_SIGN_IDENTITY="<certificate SHA-1>" scripts/build-app.sh
   ```

   For a practice build, `RECALL_FEED_PUBLIC_KEY` and `RECALL_FEED_URL` replace the real update key and address. The build says so, and `release` refuses it unless you pass `--practice`. It compares every other app with the four values and the real address.

   `security find-identity -v -p codesigning` lists the SHA-1 next to each identity. Use it instead of the identity's name. With an individual membership the name holds the member's legal name, and it would end up in shell history and logs, so a shipping build refuses it. Don't share the output of that command or of `codesign -d`. The name belongs only in the signature. `release.json` holds the team ID, not the name.

   Only shipping mode, opted into with `RECALL_SHIPPING=1`, adds the feed. A build without it, an ad hoc build or an Apple Development build is refused in the next step.

3. Check the build. This reads the bundle and its signatures only:

   ```sh
   /usr/bin/python3 -IB scripts/distribute.py preflight --app build/Recall.app --revision "$(git rev-parse HEAD)" [--publish-drive-client]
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

The release never changes `build/Recall.app`. It copies it, notarizes and staples the copy, draws the download window and builds the disk image, signs, notarizes and staples that, zips the app for updates, and writes the checksums and `release.json`. Then it checks everything again and only then moves the folder into place. Apple's notary results stay in a private temporary folder whose path it prints. They are not part of the release.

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

Run it from the revision the release was made from. This needs no credentials. It mounts the disk image read-only and hidden, and asks Apple whether the app's notarization ticket is valid, so it needs the network.

## What leaves the Mac

- Notarization uploads the app and the disk image to Apple. That includes everything in the bundle, such as a Google Drive client ID and secret if the build has one. The release stops unless you pass `--publish-drive-client` for such a build, because publishing the download publishes them too.
- The release refuses an app without the license notices of the software it includes (`Contents/Resources/Licenses.txt`). `scripts/build-app.sh` collects them from the packages it builds with.
- The release refuses verification-only builds, attended update-channel builds and bundles that contain the builder's home folder path.
- The release refuses a build whose update settings could check or install on their own. Update checks stay off until the person opts in from Recall.
- Nothing else is sent. The release writes no logs or local paths into the public files.

## Optional command-line tools

To check the disk image, download `Recall.dmg` and `SHA256SUMS` from the same release. Run `shasum -a 256 Recall.dmg` in the download's folder. If your browser gave the file another name, such as `Recall (1).dmg`, use that name in quotes. The result must match the line for `Recall-<version>.dmg` in `SHA256SUMS`. It is the same file under two names.

To use the `recall` command, link it onto your PATH.

```sh
mkdir -p ~/.local/bin
ln -s /Applications/Recall.app/Contents/MacOS/recall ~/.local/bin/recall
```

Use `~/Applications/Recall.app` in that line if you put Recall in your home folder's Applications. Add `~/.local/bin` to your PATH if `recall status` is not found.

## Limits

- `verify` needs the network for Apple's notarization check.
- Intel Macs are not supported, even when a bundled framework carries an Intel slice.
