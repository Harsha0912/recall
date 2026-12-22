# Publish a signed Sparkle feed from shipping builds only

Recall's public updates come from Sparkle 2. This decision covers the
build side: which builds get a feed, how they are signed, where the feed
and archives live, and how a release checks the appcast before it goes
up. The app side, consent and the safe relaunch belong to the
[Sparkle updater decision](2026-12-18-ship-background-updates-with-sparkle.md).

## Every other build has no feed

`scripts/build-app.sh` keeps its current behavior unless
`RECALL_SHIPPING=1`. Development builds signed with Apple Development,
verification builds and ad hoc CI builds get no `SU*` keys, so the
updater reports that this build cannot update and never touches the
network. Setting `RECALL_FEED_URL` or `RECALL_FEED_PUBLIC_KEY` without
`RECALL_SHIPPING=1` stops the build, so a half-configured feed cannot
slip into an internal build.

When Sparkle is in the build products, every build embeds it, removes
its XPC services and signs it inside out. Recall is not sandboxed, so it
needs neither service. A build that links Sparkle without the framework
stops.

## A shipping build refuses incomplete input

`RECALL_SHIPPING=1` is checked before compiling and again before
stamping. It needs all of these:

| Input | Rule |
| --- | --- |
| `RECALL_SIGN_IDENTITY` | Set explicitly, never `-`. The script does not pick one. |
| `RECALL_FEED_PUBLIC_KEY` | Canonical Base64 of a 32-byte Ed25519 key from Sparkle's `generate_keys`, not all zero |
| `RECALL_FEED_URL` | Optional. Defaults to `https://github.com/Harsha0912/recall/releases/latest/download/appcast.xml`. HTTPS with a dotted host, no user, query or fragment |
| `RECALL_VERIFICATION_ONLY` | Unset or 0 |
| `RECALL_UPDATE_*` | Unset. An attended update channel build is never public. |
| Source | A clean revision, stamped as `RecallRevision` and `RecallSchemaVersion` |
| Sparkle | In the build products and linked by `RecallApp` |

The build then adds these keys to `Info.plist`, all or none. The plist
is written through a copy and keeps its mode.

| Key | Value | Why |
| --- | --- | --- |
| `SUFeedURL` | the feed URL | |
| `SUPublicEDKey` | the public key | Sparkle refuses archives it did not sign |
| `SUVerifyUpdateBeforeExtraction` | true | Check the archive before unpacking it |
| `SURequireSignedFeed` | true | The appcast itself must carry a valid signature |
| `SUEnableAutomaticChecks` | false | Sparkle never asks on its own. Updates stay off until the user chooses in Settings. |
| `SUAutomaticallyUpdate` | false | Nothing installs silently until the person chooses it |
| `SUAllowsAutomaticUpdates` | true | The person may choose automatic updates |
| `SUEnableSystemProfiling` | false | No system profile leaves the Mac |
| `SUScheduledCheckInterval` | 86400 | At most one background check a day |
| `SUSignedFeedFailureExpirationInterval` | integer 0 | A feed with a bad or missing signature is refused for good |
| `SUAllowsKeyRotationBeforeExtraction` | false | Recall ships zip updates. Sparkle 2.11 reads this key. |
| `SUAllowsPackageUpdates` | false | Recall never ships an installer package. Sparkle 2.11 reads this key. |

No installer launcher or other XPC service key is set.
`SURequireFeedBundleIdentifier` waits for Sparkle 2.11.

Sparkle 2.10.1 reads `SUSignedFeedFailureExpirationInterval`. Its
`Sparkle` binary names the key, but not the three 2.11 keys above.
By default, Sparkle stops refusing a badly signed feed after 20 days
and accepts a reduced copy of it. Recall sets the interval to 0, so a
failing feed signature never expires into trust. Like every other `SU*`
key, it is stamped only into an opt-in `RECALL_SHIPPING=1` build, and
updates stay off until the person turns them on. The cost: a lost or
replaced feed key stops updates for every install until the person
downloads a new build. Recall has no key rotation before Sparkle 2.11
anyway.

## Signing

A shipping build signs with `--force --timestamp --options runtime`,
without `--deep`, from the inside out: Sparkle's `Autoupdate`, its
`Updater.app`, `Sparkle.framework`, `SQLCipher.framework`, then
`recall` and `Recall.app`. Only `recall` and the app get
`scripts/Recall.entitlements`. Development and ad hoc builds keep
`--timestamp=none`, so they still build offline.

After signing, a shipping build checks every one of those items. Each
must name `Developer ID Application` as its first authority and chain to
`Developer ID Certification Authority` and `Apple Root CA`. Each also
needs a secure `Timestamp`, the hardened runtime flag and no ad hoc or
linker signature. All items must share one team. Helpers and frameworks
must carry no entitlements, and `recall` and the app must carry exactly
`Recall.entitlements`. A failed check deletes the bundle, so no shipping
bundle is left half-made. The release still notarizes and staples a
copy.

## Feed and archive URLs

The app reads the feed from GitHub's `latest` alias. Every enclosure
names its own release:
`https://github.com/Harsha0912/recall/releases/download/<tag>/Recall-<version>.zip`.
So an old feed can never point at a newer or replaced file. Each release
carries its own `appcast.xml` and its zip, and it must be marked as the
latest release for the alias to move.

## The feed signing key

The private EdDSA key lives only in the release operator's Keychain,
under the dedicated account `io.github.harsha0912.recall.updates`.
Sparkle's default `ed25519` account is never used, so a key that another
app shares cannot sign Recall's feed. Only the release operator sets
this up, once, with Sparkle's own tool:

```sh
generate_keys --account io.github.harsha0912.recall.updates
```

It prints the public key for `RECALL_FEED_PUBLIC_KEY`.
`generate_keys --account io.github.harsha0912.recall.updates -p` prints
it again later. Right after setup, the operator exports one backup with
`-x <file>`, keeps it offline and encrypted, and deletes the file. On a
new Mac, `-f <file>` imports it under the same account. Workers, CI and
tests never run `generate_keys`, never read the key and never touch the
Keychain.

If the key is lost and no backup exists, installed copies cannot accept
any later update. Signed feed failures never expire, and Sparkle 2.10.1
cannot rotate keys. The operator then makes a new key, ships a release
with the new public key as a manual download, and says on the release
page that earlier builds must be replaced by hand. If the key may have
leaked, the operator does the same and stops publishing feeds signed
with the old key.

## Producing the appcast

The release lead runs this after the notarized release folder exists.
Workers and CI never do.

```sh
scripts/make-appcast.sh --release <release folder> --tag <tag> \
    --public-key <SUPublicEDKey> --sparkle-bin <Sparkle bin folder> --out <new folder>
```

`--sparkle-bin` must be the `bin` folder of the same Sparkle release
the app links. The script reads the Sparkle version pinned in
`Package.resolved` and refuses tools whose `CHANGELOG` names another
version. SwiftPM keeps that folder under
`.build/artifacts/sparkle/Sparkle/bin`. Before signing, the script reads
each tool's `--help` and refuses if an option it needs is missing. That
covers `--account`, `--download-url-prefix`, `--maximum-deltas`,
`--maximum-versions` and `-o` for `generate_appcast`, and `--account`
for `sign_update`. All of them appear in the 2.10.1 help.

It copies the single `updates/Recall-*.zip` into a private folder and
unpacks it to read the app's own `Info.plist`. It then runs Sparkle's
`generate_appcast --account io.github.harsha0912.recall.updates` with
the release's download prefix, no deltas and one version. If the feed
comes back unsigned, it runs
`sign_update --account io.github.harsha0912.recall.updates` on it. The
account is fixed in the script. It never passes a key file or a key
string. Sparkle reads the private key from the operator's Keychain, and
the script never sees it. The new `appcast.xml` is written only after
the offline check below passes. A later hand edit breaks the signature.

## Checking an appcast offline

```sh
node scripts/appcast.mjs check appcast.xml --public-key <SUPublicEDKey> \
    [--archive Recall-<version>.zip --tag <tag> --sha256 <hex> --app-plist <Info.plist>]
```

The check needs no network, keys or credentials besides the public key.
It verifies the trailing `sparkle-signatures` block over the bytes up to
`</rss>`, as Sparkle does, and parses only those signed bytes. It
refuses these:

- a DOCTYPE, entity, CDATA section or processing instruction
- release notes, channels, deltas, critical or informational updates
- package installs, or any element or attribute outside a short list
- an enclosure that is not an HTTPS asset of this repository's tagged
  release, or that uses `latest`
- a non-canonical signature or a bad length
- a minimum macOS below 14
- a repeated version

With `--archive` it checks the archive's length, SHA-256 and EdDSA
signature. With `--app-plist` it checks that the archived app carries
the same feed URL, public key and versions, has signed feeds turned on,
and sets `SUSignedFeedFailureExpirationInterval` to the integer 0. It prints a summary without local paths and exits 1 on any failure.

## Tests

`node --test scripts/appcast.test.mjs` and
`bash scripts/test-build-signing.sh` use synthetic keys made for the
run. Shell stand-ins replace `codesign`, `otool`, `git` and Sparkle's
tools, including their `--help`. The tests check that every Sparkle call
names the dedicated account, and that a version or option mismatch
stops the script before Sparkle runs. Nothing is signed for real,
nothing reaches the network, and no key, Keychain or identity is read. The signature format was compared with
Sparkle's public signed sample appcast.

## What it costs

The first shipping build needs a real Developer ID identity and the
release Keychain key, so only a signed rehearsal can show that the build
gate and `make-appcast.sh` pass end to end. Release notes are left out
because unsigned notes would fail `SURequireSignedFeed`, so update
alerts show only the version. `CFBundleVersion` must grow with every
release, or Sparkle offers nothing. The feed URL and key go into the
app, so moving the feed or replacing the key needs a release that still
trusts the old ones.

## Build order

Build the command first and the app last. SwiftPM can remove Sparkle from the products folder when the last requested product is the command, because only the app links the framework. Packaging must fail if the executable links a framework that is absent.
