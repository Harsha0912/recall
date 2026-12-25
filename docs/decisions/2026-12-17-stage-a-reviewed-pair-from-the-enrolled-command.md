# Stage a reviewed pair from the enrolled command

`UpdateProducer.proposal` and `UpdateProducer.stage` had no caller outside the
tests. An operator with two signed enrolled builds had no command that printed
the bytes a reviewer signs, and no command that placed a signed pair where
`recall update run` reads it. Three commands under the hidden `recall update`
now do both. They start no host, stop no recorder, sign nothing and create no
key or enrollment.

These commands have not run against two validly signed enrolled builds. The
tests use a review key made in the test process and simulated code
signatures. Treat the first real use as an attended rehearsal. The rehearsal
needs two enrolled builds signed with the same certificate, because the
identity checks refuse a pair whose signer differs. The commands enroll no
Mac, and staging a pair installs nothing.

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
   "$RECALL" update propose --candidate "$CANDIDATE" --valid-minutes 60 > "$PROPOSAL" &&
       shasum -a 256 "$PROPOSAL"
   ```

   The window starts now. It must last through the review, the stage, the
   run, your approval and the health check. A host cannot switch after it
   ends.

3. Give the file to the independent reviewer. Tell the reviewer the SHA-256
   through a different channel from the one that carried the file. The
   reviewer checks the artifacts and the release evidence and reads the file.
   The `digest` and `permissionIdentity` fields are Recall's own hashes. To
   check them, the reviewer runs `update inspect` with the command inside
   their own copy of the installed build, on their own copy of the candidate,
   and compares both build objects with the file. The copies must keep every
   file mode, because the digest covers it.

   The reviewer then signs the exact bytes of the file with plain Ed25519, as
   in RFC 8032, using any tool that signs raw bytes. The key is the one whose
   public half the installed build carries in `RecallUpdateReviewKey`, as
   Base64 of the 32 raw bytes. A signature over a hash of the file, or in the
   Ed25519ph, minisign or SSH format, does not verify. Recall has no command
   that signs. The reviewer returns the 64-byte signature as one line of
   padded Base64 in the standard alphabet. Put that line in `$SIGNATURE`.

4. Stage the pair. Before you do, list `$DATA`. Stop if `updates.sealed` is
   missing after an earlier update ran from this folder.

   ```sh
   "$RECALL" update stage --data-dir "$DATA" --candidate "$CANDIDATE" \
       --proposal "$PROPOSAL" --signature "$SIGNATURE"
   ```

   On success it prints `Staged update to`, the first 12 characters of the
   candidate revision, the sequence and the expiry, then
   `Nothing was started.`

5. Continue with `"$RECALL" update run --data-dir "$DATA"`, as in
   [the one-shot host decision](2026-12-16-run-enrolled-updates-from-a-one-shot-host.md).
   Its enrollment, session key and approval rules are unchanged. The
   enrollment `source` is the `revision` and `digest` of `installed` that
   `update inspect` prints.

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
- A data folder that already has a staged pair or update history is not
  supported. `stage` refuses when `pending-update` or `updates.sealed` exists.
  A later release needs `UpdateProducer.stageNext`, which has no command yet.
  No command removes a staged pair. A pair that expired before the host used
  it stays in `pending-update` and blocks the next `stage`. Removing it is a
  separate attended decision.
- `stage` cannot tell that `updates.sealed` was lost. The host then starts a
  new history from the staged review, as it did before this change. The
  [signed review decision](2026-12-13-assess-signed-release-reviews-offline.md)
  says never to do that after a loss.
- `--valid-minutes` accepts 1 to 10080, the longest enrollment. The issue time
  is this Mac's clock when `propose` runs.

## Refusals

Every refusal prints `Error:` and one line to standard error and exits 1. It
leaves the data folder as it was. A malformed flag exits 64. A `stage` that
is killed while it copies can leave a `.pending-` folder that nothing reads.

| Message after `Error:` starts with | Cause |
| --- | --- |
| This build is not enrolled | The command does not run from an enrolled bundle, or runs through a symbolic link |
| One of the two apps | A bundle is incomplete, not validly signed or not enrolled. `inspect` and `propose` also say this when an `Info.plist` belongs to another user or others can write it |
| The candidate does not continue | Signer, permissions, schema, channel, review key or sequence order differs, a file changed, or the proposal names another candidate |
| The candidate is the revision | `inspect` or `propose` got a candidate with the installed revision |
| The signature does not approve | Altered or not canonical proposal, wrong key, or outside the validity window, including a window that ends during the copy. `stage` also says this for a signed proposal that names the installed revision as the candidate |
| This data folder already holds | `pending-update` or `updates.sealed` exists |
| Run this from Current.app | The command runs from another bundle, or the data folder is not private and owned by the user |
| The pair could not be read or staged | The proposal file cannot be read, or another fault such as a full disk during the copy |

## What the tests prove

`swift test --filter UpdatePairTests` and `swift test --filter
pairCommandsStayHiddenAndRefuseAnUnenrolledBuild` run the real producer on two
disposable enrolled bundles. They cover one staged pair that `UpdateStage`
reads back, six pairs that get no proposal, and eleven refused stages. Each
refusal compares every file in the data folder before and after. One more
test shows that a build's own `Info.plist` supplies the key and that the real
code signature check refuses the unsigned test bundles.

The tests create a review key in the test process and simulate the code
signatures. They call `UpdatePair` with that key. That shows `UpdatePair`
passes the right bytes to the producer's checks. It is not an approval. An
approval is a signature from the reviewer's private key, which no test,
command or automated worker holds. No test runs a command from an enrolled
bundle through a successful `propose` or `stage`. That needs an attended
signed rehearsal.

See `Sources/RecallKit/UpdatePair.swift`,
`Sources/RecallCLI/UpdatePairCommand.swift` and
`Tests/RecallKitTests/UpdatePairTests.swift`.
