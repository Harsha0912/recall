# Verify embedded Sparkle in the update identity

Builds now embed `Sparkle.framework` whenever Sparkle is in the build
products. The update identity check used to refuse every symbolic link it
did not know, and Sparkle brings eight of them. So an enrolled build with
Sparkle could not pass `recall update`, the staged preview or the update
host. This decision teaches the check the one layout Sparkle 2.10.1 ships
with, and nothing wider.

## What is accepted

Sparkle is optional. An app without it is checked exactly as before. When
any file sits under `Contents/Frameworks/Sparkle.framework`, the whole
layout below must be present and nothing else may be:

| Path | Rule |
| --- | --- |
| `Versions/Current` | A link to `B` |
| `Sparkle`, `Autoupdate`, `Updater.app`, `Resources` | Links to `Versions/Current/<name>`, required |
| `Headers`, `Modules`, `PrivateHeaders` | Same links, optional |
| `Versions/B/Sparkle` | A dylib, arm64, or arm64 and x86_64 |
| `Versions/B/Autoupdate` | An executable, arm64, or arm64 and x86_64 |
| `Versions/B/Updater.app/Contents/MacOS/Updater` | The same, and the only file in that folder |
| `Versions/B/Resources/Info.plist`, `Versions/B/Updater.app/Contents/Info.plist` | Required |

Each link must name exactly that target, and the real folder or file it
points at must exist inside `Versions/B` without another link on the way.
Any other link, any other version folder, any `XPCServices` folder, any
`.xpc`, `.app`, `.framework`, `.bundle`, `.appex` or `.plugin` other than
`Updater.app`, and any executable file other than the three binaries
stops the check. Hard links stop it, as before. Every file is hashed into
the build digest, so a changed helper fails an approval.

## Who may sign it

The framework, `Autoupdate` and `Updater.app` must each:

- be signed by the same team as `RecallApp`,
- carry exactly `org.sparkle-project.Sparkle`,
  `org.sparkle-project.Sparkle.Autoupdate` and
  `org.sparkle-project.Sparkle.Updater`,
- have no entitlements and a designated requirement,
- have the hardened runtime flag set.

`codesign` names a bare executable after its file and a UUID unless told
otherwise, so packaging signs `Autoupdate` with its Sparkle identifier.

## What does not change

- `RecallApp`, `recall`, the digest worker, SQLCipher and llama keep every
  check they had. Executables in `Contents/MacOS` still must be arm64 only.
- Sparkle is not part of the permission identity. Adding Sparkle to a build
  does not look like a permission change, and an upgrade from a build
  without Sparkle still passes.
- No stored value, schema or approval format changes. The runtime flag is
  read from the signature but not encoded, so existing approvals still match.

## Where to look

`Sources/RecallKit/UpdateIdentity.swift`, the Sparkle tests in
`Tests/RecallKitTests/UpdateIdentityTests.swift`, and `sign_sparkle` in
`scripts/lib/build-signing.sh` with its case in
`scripts/test-build-signing.sh`.

## Not chosen

- Pinning the Sparkle version. An installed app would then refuse every
  later Sparkle release, with no way to update past it.
- Accepting any framework's links generically. That would widen what an
  unknown bundle may carry.
- Leaving Sparkle out of packaging. That keeps updates broken for the
  release that needs them.
