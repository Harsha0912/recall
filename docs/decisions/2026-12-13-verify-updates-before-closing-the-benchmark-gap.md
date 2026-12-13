# Verify the restarted build before closing the benchmark gap

[`UpdateCheck`](../../Sources/RecallKit/UpdateTransaction.swift) models manual
and daily update checks offline. No UI or scheduler calls it. Recall does
not use this model to install updates.
A manual check skips the daily wait. Both paths protect the first 24 hours of an
active benchmark. Unknown benchmark state blocks an update.

## Why a separate transaction

[`scripts/install.sh`](../../scripts/install.sh) stages a copy and checks
certificate signatures. Its exit trap can restore a previous app during installation.
It removes the backup before reopening the app. It accepts some unsigned builds
and has no same-team, schema, capture, search, or MCP health check.
A successful installer exit gives too little evidence for unattended updates.
A running process or an active microphone alone also says little about retrieval.

The offline model requires a reviewed pair of builds. The adapter must authenticate
the review, including release order and compatibility, and verify the exact app and
command signatures. It must include the signing requirement, entitlements, and
permission declarations in the permission identity. A missing verified build
blocks the transaction. This first version rejects all schema changes, so releases
with migrations need a separate upgrade plan.

## Evidence at each step

The adapter must recheck call status, safe capture, the two signed builds, and the
current schema before each action. It must preserve pause and privacy settings.
The adapter needs an exclusive lock across observation, action, and reconciliation.
The file lock below protects only the journal. Save each pending step before acting.
Replaying a saved command after a crash could exchange the bundles twice.

Keep the earlier app until a new launch produces a fresh capture and passes search
and MCP probes. Rollback requires separate proof that the previous build can still
read the current data. Exchange only app bundles. Restoring an older database
could undo a deletion. The previous app must pass the same restart checks.

Record the last capture before the stop and the first capture after the verified
restart. Their difference measures the interval between observations. It does
not establish how much content was lost. Exclude maintenance and any samples
that span the boundary. Keep the next segment separate even after rollback.

## Recovering an interrupted update

[`UpdateJournal`](../../Sources/RecallKit/UpdateJournal.swift) stores the transaction
and completed transitions together in a private local directory. The caller supplies
a dedicated key. Each write seals the checkpoint with AES-GCM, syncs a temporary
file, renames it over the previous checkpoint, and syncs the directory.
If a write fails, stop and read the journal again. The rename may have succeeded.

The model accepts either trigger through `begin`. A new transaction must continue the last verified
segment with the same launch ID and a clock at or after the last health check.
An unfinished transaction, a damaged file, or a wrong key blocks a new start.
On restart, pass the saved checkpoint ID, the approved original pair,
current benchmark state, and fresh observations to `reconcile`. It rejects stale
writers and checks the pair again without restarting the daily timer. A stopped
candidate after an interrupted launch could mean the launch never happened.
That state requires attention even when the previous build can read the data.

The journal caps sealed records at 8 MiB. Before proposing a stop, it reserves
64 KiB within that limit for the terminal transition. Each of the three builds
in a transition has six strings of up to 512 UTF-8 bytes. Even if JSON escapes
each byte as six characters, that leaves 10 KiB for keys, dates, IDs, and
other fields. The transition keeps the candidate identity even after rollback.
This check does not reserve physical disk space.

A future adapter needs a retention policy before reaching the limit.
Authentication alone cannot detect deletion
or replay of an older valid file. The adapter must protect the key and check
continuity against an independent benchmark record before acting.

## Offline checks

[`UpdateTransactionTests.swift`](../../Tests/RecallKitTests/UpdateTransactionTests.swift)
and [`UpdateJournalTests.swift`](../../Tests/RecallKitTests/UpdateJournalTests.swift)
use synthetic observations. The journal tests reopen files in temporary directories.
They do not simulate power loss or run a scheduler, installer, probes, or UI.

[`UpdateTrialTests.swift`](../../Tests/RecallKitTests/UpdateTrialTests.swift)
reopens the journal between steps for both triggers. It uses `RENAME_SWAP` to
atomically exchange two disposable bundle directories. After each exchange,
including rollback after a simulated search failure, it checks both build
identities, their distinct resource payloads and an unchanged history marker.
Synthetic capture times define the expected gap for each outcome. The trial
simulates signatures, launches and health checks. It never runs an app.

### Run the offline trial

From a macOS checkout with dependencies cached, run
`python3 -I -B scripts/verify-update-trial.py`. Swift builds the current
checkout with dependency updates and automatic resolution disabled, then
runs only the trial.
The runner requests JSON with `RECALL_UPDATE_TRIAL=generated-v1` and exits
nonzero if the test fails or the four scenarios do not agree with the fixtures.

For each trigger, `protectedAt` falls one second before the first day ends.
At `eligibleAt` the check allows the update. The gap runs from `lastCapture`
to `nextStart` on a synthetic UTC clock. Expect four seconds for version 3
and nine for rollback. Rollback starts a new segment on version 2 even though
its revision matches the original.

## Proof still needed

On a dedicated Mac, test both entry points with signed fixtures and disposable
history. Interrupt each step, change the signing identity, start a call, and
fail each probe. Verify permission continuity, retained and deleted history,
and the observer's segment boundaries before rollout.
