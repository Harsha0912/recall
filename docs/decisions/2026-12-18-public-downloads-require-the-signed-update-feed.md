# Public downloads require the signed update feed and never trust a failing feed later

A public download that cannot update itself leaves every person who installs it on that version for good, with no notice. A download whose update settings are unsafe is worse: the app turns updates off, but the release still looks complete. So `scripts/distribute.py` refuses both before anything is sent to Apple. There is no option to release without the feed.

A public build must come from shipping mode (`RECALL_SHIPPING=1`) with a Developer ID Application identity. Ad hoc and Apple Development signatures are refused. `preflight`, `release` and `verify` require these `Info.plist` settings. They include every check the app makes before it starts Sparkle. They also require the failure interval and an explicit `NO` for automatic checks:

| Key | Required value | Why |
|---|---|---|
| `SUFeedURL` | HTTPS, with a host and no user name or password | The feed is public and must not carry credentials. |
| `SUPublicEDKey` | Canonical base64 of 32 bytes, not all zero | The app treats any other key as unsafe and offers no updates. An all-zero key is a placeholder, not a key. |
| `SUVerifyUpdateBeforeExtraction` | `YES` | Sparkle checks the archive's EdDSA signature before it unpacks it. |
| `SURequireSignedFeed` | `YES` | Sparkle checks the feed's signature, not only the archive's. |
| `SUSignedFeedFailureExpirationInterval` | `0` | See below. |
| `SUEnableAutomaticChecks` | `NO` | Checks stay off, and Sparkle shows no prompt of its own, until the person opts in from Recall. |
| `SUAutomaticallyUpdate`, `SUEnableJavaScript` | absent or `NO` | Nothing installs on its own, and release notes run no script. |

`release.json` records `"sparkle": true`, and `verify` refuses a manifest that says otherwise.

## Why the feed failure interval is 0

Sparkle's Customization page describes `SUSignedFeedFailureExpirationInterval` as a failsafe. If no feed passes its signature check for that long after the first failure, Sparkle shows new updates again, without release notes or informational updates. The default is 1728000 seconds (20 days). The page says "a special value of `0` disables feed signing failures from expiring" and names no other value that does. The setting works only with `SURequireSignedFeed` on.

The pinned Sparkle 2.10.1 reads this key. Its appcast driver uses the 20-day default when the key is missing. It refuses recovery when the interval is exactly zero. Any other value, including a negative one, lets recovery start once that much time has passed since the first failure. A negative value allows it from the second failed check. So the release requires a number equal to 0, and refuses a missing key, any other number, a string or a boolean.

The cost: a lost or leaked feed key cannot be rotated through the feed. Every install then shows an update error until the person installs a new download by hand. Recall already accepts that, because it signs updates with one EdDSA key and does not plan key rotation. Since Sparkle 2.11, `SUAllowsKeyRotationBeforeExtraction` also defaults to `NO` when this interval is 0, which matches.

## What this needs from the build

`scripts/build-app.sh` in shipping mode must stamp `SUSignedFeedFailureExpirationInterval` as integer `0` together with the other feed keys. Until it does, every release stops at this check with guard `updates`, before any upload.

See `scripts/distribute.py` (`sparkle_facts`), `scripts/test_distribute.py` and `docs/distribution.md`.
