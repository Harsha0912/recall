# Run enrolled updates from a one-shot host outside the recorder

`recall update run` is the host for `UpdateAutomation`. One call holds
`update-runner.lock` and keeps one `UpdateAutomation` alive. It makes an
offer, waits at most five minutes for an approval, runs the switch, and exits.
A second `run` while one holds the lock reports `busy` and changes nothing.
Nothing starts it on a schedule. While it waits, `recall update offer` prints
the offer and `recall update approve --offer <id>` approves that exact offer
from another process. The commands are hidden from help.

The worker has to stay alive between the offer and the approval because
`UpdateAutomation` holds the pending delivery in memory. If a `run` exits
after an approval but before taking it, the next `run` cannot make a new offer
until the old one expires, within five minutes. It reports `attention` until
then.

## What must hold before a pass can stop the recorder

A pass refuses to build a recorder control and publishes `waiting`,
`notAuthorized` and the missing items in `update-status.json` unless all of
these hold:

| Blocker | Requirement |
| --- | --- |
| `workspace` | The `recall` binary runs from `<data>/Current.app` |
| `enrollment` | `<data>/update-runner.json` exists, is owned by the user, mode 0600, one link, no symlink, `activate` is true, `notAfter` is in the future and at most 7 days away, and `source` names the exact revision and digest of the staged review's installed build |
| `activationSession` | `<data>/update-session/runner-key` holds 32 bytes, mode 0600, in a 0700 folder owned by the user |
| `healthProbe` | The command supplies the Search and MCP probes |

The operator writes the enrollment and the key. The runner never creates
them. Journal and activation keys are derived from the key with HKDF under
separate labels. The enrollment is read again before every step, and a
changed or expired file withdraws authorization. Only a manual approval is
accepted, so the daily trigger never fires from this host.

## How the host knows which recorder is running

An enrolled app adds these fields to `app-status.json`:

| Field | Meaning |
| --- | --- |
| `launchID` | From `RECALL_UPDATE_LAUNCH_ID`, or generated at launch |
| `updateReady` | The same checks the update menu uses |
| `databaseSchema` | `PRAGMA user_version` of the database the app has open, read once when it opens |
| `lastSavedAt` | The last capture actually saved or updated, not an excluded, unchanged or held result |

The host reports a recorder as running only when every one of these agrees:

- the status file is owned by the user, has one link, is not writable by
  others and is not dated in the future;
- the process with that pid belongs to the user, is not a zombie, and its
  executable is `<data>/Current.app/Contents/MacOS/RecallApp`;
- the process started no later than the status was written;
- the revision in the status equals the verified identity of `Current.app`.

Anything else is `unknown`, and the supervisor does not stop or launch. A
status file that fails the file checks also reads as `unknown`, which holds
and can be retried.

Freshness, a status written within four heartbeats, does not decide which
recorder is running. The process facts above already do. It decides how far
the status can be believed. A stale status holds as uncertain, except `error`
and `needs-permission`, which capture nothing. The app writes those once and
does not heartbeat them: a failed database open has no sources, so no capture
ticks. An offer, an approval and the forward stop all need a fresh status. A file replaced by an atomic write after it was opened
(link count 0) is accepted. A pid that no longer exists is `stopped`.

The schema the supervisor compares is the one the recorder reported. The
source build must report it before an offer or a stop, and a relaunched
original must report it again before recovery completes. A different schema
always holds. A candidate that has not reported a schema yet counts as the
reviewed schema: the review only pairs builds with the same schema, and a
build that failed before opening the database must still be stoppable for
rollback. The host never opens the database or the Keychain itself.

## Stop

The host writes `updateStop` to `control.json` with the launch ID, the time,
the role (`forward` or `rollback`) and the SHA-256 of the exact
`update-runner.json` bytes it validated. It never sends the plain `quit` request, which still works as before for
`recall quit` and the menu. Older readers ignore the new field, so they never
stop.

Each stop has a role. A forward stop targets the enrolled source build; a
rollback stop targets anything else. These checks run before the journal records a stop intent, so a refusal at
this point is a hold that can be retried: call mode, pause, screen capture,
the enrollment, the launch ID, and for the forward stop only, the app's
readiness and a `lastSavedAt` from the source launch. That saved capture is
the last capture the journal records for the gap; nothing else stands in for
it. A rollback stop needs no capture, because a candidate that failed before
its first capture is exactly what it removes. The host checks all of these
again just before writing, and for a forward stop that includes a fresh
status, `recording`, `updateReady` and the saved capture. A refusal there,
after the intent, is a narrow race: nothing is sent and the pass reports
`attention`. When the app reads the request it decides again from its live
state, not the last heartbeat:

- the launch ID is its own and the request is at most 15 seconds old;
- the request carries a role and an enrollment hash, so a legacy or unbound
  request is refused;
- the enrollment file is still valid and its hash matches the request, so a
  renewed or replaced enrollment, even for the same source, withdraws it;
- the role matches what the bound enrollment says about its own revision:
  `forward` only for the source revision, `rollback` only for another one;
- no call, pause, timed pause, away state or screen capture off, read again
  from `control.json`, with an unreadable file counting as paused;
- no retention, Delete Recent, Google Drive backup or sign-in is running;
- for a forward stop, where its own revision is the enrolled source, it is
  `recording` and passes the update menu's readiness checks. A rollback stop
  skips this, so a candidate whose database failed can still be stopped.

Host and app use the same `UpdateStopGate` decision. The app decides when it
reads the request, then decides again just before quitting, and quits only if
`control.json` still holds that exact request. It quits only if all of these
hold. Otherwise it keeps running, the stop
times out, and the journal keeps its stop intent, so later passes report
`attention` and do not send the stop again. This applies to the forward stop and the
rollback stop alike. Rollback still needs a live enrollment, so revoking it
leaves a running candidate in place.

## Launch

The launch request is built in one place for the switch and for recovery.
`open -n -g` passes `RECALL_DATA_DIR` set to the exact workspace,
`RECALL_UPDATE_LAUNCH_ID`, and `RECALL_KEYCHAIN_SERVICE` and
`RECALL_MODELS_DIR` when the host has them. Test hooks and tuning variables
are not passed. Only a changed bundle identity before the spawn, or a failed
spawn, is `notStarted`. A non-zero exit from `open` is an uncertain launch and
is not retried.

## Health

- Evidence is `lastSavedAt` from the new launch, at or after its start. With
  it, the host needs a timeline entry since that capture and an MCP
  `tools/list` reply listing tools. A missing database, an empty timeline or no
  reply is `pending`, not failure.
- The MCP probe sends its `tools/list` request through the server's
  synchronous handler. It parses, reloads the sharing settings, dispatches and
  encodes exactly as the asynchronous handler does, and answers `tools/call`
  and `resources/read` with an error instead of waiting. The host thread
  never blocks on a Swift task.
- An MCP error reply, or a launch still reporting `error` or
  `needs-permission` after a startup grace of half the health limit (at most
  10 seconds) with no saved capture, is confirmed unhealthy and rolls back.
  Such a launch counts as safe to stop because it is not capturing.
- The app publishes `starting` before its database opens. A launch in
  `starting` is uncertain, so nothing is stopped or launched, and the same
  `run` keeps passing while it settles. A pass that saw a launch still
  starting and then held also counts, because the status may have moved on
  before the hold was labelled. Only time spent holding counts against the
  budget of three times the launch and health limits. Other holds, such as a call, pause, busy recorder
  or revoked enrollment, end the run at once. A launch still `starting` with no
  message after the health limit is confirmed unhealthy and rolls back. A
  `starting` status with a message, which the app shows during a database
  upgrade or pending setup, stays uncertain without a time limit and is never
  stopped. Asleep and screen locked appear as `paused` and hold. The recovery gap runs from the source's last
  saved capture to the relaunched original's first saved capture.
- With no evidence by the end of the health limit, because every capture was
  excluded, unchanged or held, the pass holds with `waiting` and keeps the
  candidate running. A later pass checks again. It never rolls back for
  missing data.

Pause, call mode, screen capture off and a not-ready app hold the switch
before the stop. A recorder that is not ready cannot be approved.

The enrolled app's own receipt in `StagedUpdatePreview` stops writing
`update-status.json` once `update-runner.json` exists, so the two writers do
not overwrite each other.

## Checked without a device

`swift test --filter UpdateRunnerTests` compiles a small arm64 recorder with
`clang`, places it in two disposable enrolled bundles with simulated
signatures and a throwaway review key, and spawns it through the same launch
request. The stand-in refuses to start unless `RECALL_DATA_DIR` is its own
workspace. It writes the real `app-status.json` fields and applies the
`updateStop` checks the app applies.

The suite covers the locked prerequisites, a switch after the exact approval,
one `run` holding its offer while a separate approval arrives, a call hold, a
busy recorder, a status file naming another process, a missing or different
schema, a call, pause or revoked enrollment arriving after the host's last
check, an approval revoked before the next pass, a pass interrupted mid-switch
and resumed by a new runner, a stop that never finishes, a candidate with no
saved captures that holds, a source with no saved capture that is never
stopped, candidates in `error` without a schema and in `needs-permission` with
no capture timestamps that roll back exactly once with the measured gap, a call
before the rollback stop, a rollback interrupted at every step and resumed by
new runners, a refused rollback stop that is not sent again, status files that
fail the file checks, a candidate that dies at launch or reports another
launch ID, a tampered candidate and an ordinary quit. The stand-in publishes
`starting` without schema, readiness or captures before it settles, like the
app, and the suite covers `starting` then healthy, `starting` then `error`,
`starting` until the health limit, a database upgrade in `starting`, a pause,
call or revocation during startup, and restarted runners during startup.
Before its database opens the stand-in shows `starting` with `Setup pending`,
as the app does. Its database-failure mode then writes one `error` and nothing
more, and the suite scales the freshness limit below the health limit, as in
production, to show that the rollback still finishes. A source whose status
stops updating is never offered or stopped.

Each rig test waits for one of a bounded number of slots, one per processor
and at least two, without holding a thread. It then runs its blocking body on
dedicated dispatch threads through a task executor preference, so the waits
and spawned stand-ins never occupy the Swift cooperative pool that the other
tests in the same process share.

`swift test --filter updateHealthProbes` runs the CLI's Search and MCP probes
against a temporary database with an in-memory key. A server test checks that
the synchronous and asynchronous handlers give the same replies with readable
and unreadable sharing settings. Nothing records, signs, installs or touches a
real recorder.

## Still not proven

- LaunchServices launch with `--env`, and the app's own stop gate, have not
  run against a real recorder. They need an attended, signed install.
- `updateReady` is only as fresh as the last status write, up to one
  heartbeat old. The app's stop gate reads its live state instead.
- Capture times in the status file have whole-second precision.
