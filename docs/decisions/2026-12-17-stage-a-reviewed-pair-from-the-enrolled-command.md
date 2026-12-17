# Stage a reviewed pair from the enrolled command

`UpdateProducer` had no caller outside the tests. An operator with two signed
enrolled builds had no command that printed the bytes a reviewer signs, and no
command that placed a signed pair where `recall update run` reads it. Three
commands under the hidden `recall update` now do both. They start no host,
stop no recorder, sign nothing and create no key or enrollment.

## Use it

`$DATA` is the data folder that holds the installed enrolled `Current.app`.
`$CANDIDATE` is the new signed enrolled app. `$PROPOSAL` is a new file for the
reviewer. Give them as real paths. The identity checks refuse a path that
passes through a symbolic link, and `/tmp` is one.

Run every step with the command inside the installed build. Another `recall`
on the path would describe the bundle it runs from, not `Current.app`. A
symbolic link to the command reports that the build is not enrolled.

```sh
RECALL="$DATA/Current.app/Contents/MacOS/recall"
```

1. Check the pair. This prints the channel, both sequences and both build
   identities as JSON. It exits 1 when the candidate cannot follow this build.

   ```sh
   "$RECALL" update inspect --candidate "$CANDIDATE"
   ```

2. Write the proposal. The file holds exactly `Review.signingBytes()`. The
   first line is `recall.release-review.v1`. The second line is the JSON that
   names both builds, the channel, both sequences and the validity window in
   Unix seconds. The file has no final newline.

   ```sh
   "$RECALL" update propose --candidate "$CANDIDATE" --valid-minutes 60 > "$PROPOSAL"
   shasum -a 256 "$PROPOSAL"
   ```

3. Give the file to the independent reviewer. Tell the reviewer the SHA-256
   over a second path. The reviewer checks the artifacts and the release
   evidence and reads the file. The `digest` and `permissionIdentity` fields
   are Recall's own hashes. To check them, the reviewer runs `update inspect`
   on their own copies of both builds and compares both build objects with the
   file.

   The reviewer then signs the exact bytes of the file with plain Ed25519, as
   in RFC 8032. The key is the one whose public half the installed build
   carries in `RecallUpdateReviewKey`. A signature over a hash of the file, or
   in the Ed25519ph, minisign or SSH format, does not verify. Recall has no
   command that signs. The reviewer returns the 64-byte signature as one line
   of padded Base64. Put that line in `$SIGNATURE`.

4. Stage the pair.

   ```sh
   "$RECALL" update stage --data-dir "$DATA" --candidate "$CANDIDATE" \
       --proposal "$PROPOSAL" --signature "$SIGNATURE"
   ```

5. Continue with `recall update run`, as in
   [the one-shot host decision](2026-12-16-run-enrolled-updates-from-a-one-shot-host.md).
   Its enrollment, session key and approval rules are unchanged.

## What the commands trust

- The installed build is the bundle the command runs from. No flag names it.
- The channel and the review key come from that bundle's `Info.plist`. A flag,
  the proposal or the candidate cannot supply them. `UpdateIdentity` then
  requires the same key and channel in both signed bundles.
- The commands read both sequences from the bundles. `UpdateProducer.proposal`
  rejects a pair whose signed stamps disagree.
- `stage` takes the proposal file and a detached signature. It decodes the
  file, encodes it again and requires the same bytes. It accepts no review
  file with a signature inside.
- `stage` calls `UpdateProducer.stage`, which authenticates the signature,
  checks the validity window, verifies both builds and the copy, and publishes
  `pending-update` without overwriting.
- `stage` also refuses when `pending-update` or `updates.sealed` exists. A
  later release needs `UpdateProducer.stageNext`, which has no command yet.
- `stage` cannot tell that `updates.sealed` was lost. The host then starts a
  new history from the staged review, as it did before this change. The
  [signed review decision](2026-12-13-assess-signed-release-reviews-offline.md)
  says never to do that after a loss. Check the folder before you stage.
- `--valid-minutes` accepts 1 to 10080, the longest enrollment. The issue time
  is this Mac's clock when `propose` runs.

## Refusals

Every refusal prints `Error:` and one line to standard error, exits 1 and
leaves the data folder as it was. A malformed flag exits 64. A `stage` that
is killed while it copies can leave a `.pending-` folder that nothing reads.

| Message after `Error:` starts with | Cause |
| --- | --- |
| This build is not enrolled | The command does not run from an enrolled bundle |
| One of the two apps | A bundle is incomplete, not validly signed or not enrolled |
| The candidate does not continue | Signer, permissions, schema, channel, review key or sequence order differs, or a file changed |
| The candidate is the revision | Both builds have the same revision |
| The signature does not approve | Altered, missing or not canonical proposal, wrong key, or outside the validity window, including a window that ends during the copy |
| This data folder already holds | `pending-update` or `updates.sealed` exists |
| Run this from Current.app | The command runs from another bundle, or the data folder is not private and owned by the user |
| The pair could not be read or staged | Another fault, such as a full disk during the copy |

## What the tests prove

`swift test --filter UpdatePairTests` and `swift test --filter
pairCommandsStayHiddenAndRefuseAnUnenrolledBuild` run the real producer on two
disposable enrolled bundles. They cover one staged pair that `UpdateStage`
reads back, six pairs that get no proposal, and ten refused stages. Each
refusal compares every file in the data folder before and after.

The tests create a review key in the test process and simulate the code
signatures. That shows the commands pass the right bytes to the right checks.
It is not an approval. An approval is a signature from the reviewer's private
key, which no test, command or automated worker holds. The commands have not
run against two validly signed enrolled builds. That needs an attended signed
rehearsal.

See `Sources/RecallKit/UpdatePair.swift`,
`Sources/RecallCLI/UpdatePairCommand.swift` and
`Tests/RecallKitTests/UpdatePairTests.swift`.
