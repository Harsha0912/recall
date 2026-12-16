# Drive staged updates from one locked worker and publish a redacted status

`UpdateAutomation` is the host that drives `UpdateSupervisor` for a reviewed
pair in `pending-update`. It holds one worker lock on the workspace for each
pass. A second worker that finds the lock held reports `busy` and changes
nothing. Each pass does one of three things:

1. With no journal entry in flight, it checks the staged pair in the
   background and offers it through `UpdateActivation`. The offer lasts at
   most five minutes.
2. When the offer has a manual or due daily request, it reserves the release
   and advances the journal one checkpoint at a time, up to 12 steps and 10
   minutes per pass.
3. When a release is already in flight, it resumes from the latest
   checkpoint.

The switch never starts without a request taken after the offer was made. A
call, pause, unsafe capture, uncertain safety, active writes or a daily
request while the user is active all hold the switch before the stop and
report why. If a call is already active when the request is taken, the
request is used up and the next pass makes a new offer. If the approval
expires while the switch is held, the release is cancelled before the stop
and its sequence stays consumed.

`UpdateRecorder` gives the supervisor bounded waits. It allows 30 seconds for
the stop, 30 seconds for the launch and 120 seconds for the first capture.
Before it signals a stop it checks the exact launch ID. A stop that does not
finish leaves the journal holding a stop intent, and later passes report
`attention` without sending it again. A build that never captures rolls back
to the original bundle, and the status reports the capture gap.

The start port throws `UpdateTransaction.LaunchFailure.notStarted` only when it
knows no process started, for example when the launch was refused. Only that
error rolls back. Any other error, a lost acknowledgement, or a launch that
does not appear within 30 seconds may still have started the build. If the
recorder is then stopped, reconciliation records `needsAttention` in the
journal and clears the launch intent flag. If an unexpected launch is still
running, the journal stays at the launch step with its intent kept. Either way
the status reports `attention`, and the worker never swaps the bundles or
launches again.

## Production stays off

`UpdateRecorder.disabled` is the only recorder control in the product. A
pass with it reports `waiting` and `notAuthorized`, and the supervisor never
reaches the stop. The enrolled app's existing background check,
`LocalUpdateMonitor` through `StagedUpdatePreview.inspectAndRecord()`, writes
the same status file as a gated receipt. It lists what is still missing.

| Blocker | Needed before a live switch |
| --- | --- |
| `workspace` | The attended install runs Recall from `<data>/Current.app` |
| `activationSession` | A production key for the activation session, kept out of tests |
| `recorderControl` | A worker outside the recorder that can stop and launch it |
| `launchIdentity` | The recorder publishes the launch ID it was started with |
| `healthProbe` | First capture, Search and MCP checks against the new launch |

## Status for a coordinator

The file `update-status.json` sits in the data directory or the workspace
with mode 0600. It holds revision prefixes, sequence numbers, phase, reason,
capture gap and blockers. It holds no paths, digests, keys, screen text or
capture content.

```json
{"blockers":["workspace","activationSession","recorderControl","launchIdentity","healthProbe"],
 "checkedAt":"2027-01-15T08:00:00Z","phase":"waiting","running":"aaaaaaaaaaaa",
 "verified":"bbbbbbbbbbbb","wait":"notAuthorized"}
```

| Field | Values |
| --- | --- |
| `phase` | `idle`, `unverified`, `offered`, `waiting`, `switching`, `updated`, `rolledBack`, `cancelled`, `attention` |
| `wait` | `call`, `paused`, `unsafeCapture`, `uncertain`, `busy`, `notIdle`, `notAuthorized`, `ineligible` |
| `running` | First 12 characters of the running revision |
| `installed` | Revision on disk when it differs from the running one |
| `verified` | First 12 characters of the staged reviewed candidate |
| `sequence` | Release sequence of the staged candidate |
| `recovery` | `restored` and `captureGapSeconds` after an update or rollback |

Read it with `UpdateAutomationReport.read(in:)`.

## Check it without a device

`swift test --filter UpdateAutomationTests` stages two disposable enrolled
bundles with a throwaway review key and simulated code signatures. It runs
the real producer, offer, journal, supervisor and file exchange. The recorder
is simulated in memory on a controlled clock. The suite covers success, every
hold reason, a fresh approval after a call, the disabled production recorder,
expiry and cancellation, a stop that never finishes, a refused or silent
candidate that rolls back, a second worker, a tampered candidate and the
app's gated receipt. Nothing records, signs, installs, stops or launches a
real process.

A signed rehearsal on a device still has to measure the real downtime and
show that recording continues after the switch.
