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

The app adds two fields to `app-status.json`: `launchID`, taken from
`RECALL_UPDATE_LAUNCH_ID` or generated at launch, and `updateReady`, which an
enrolled build sets from the same checks the update menu uses. The host
reports a recorder as running only when every one of these agrees:

- the status file is owned by the user, has one link, is not writable by
  others and is fresh;
- the process with that pid belongs to the user, is not a zombie, and its
  executable is `<data>/Current.app/Contents/MacOS/RecallApp`;
- the process started no later than the status was written;
- the revision in the status equals the verified identity of `Current.app`.

Anything else is `unknown`, and the supervisor does not stop or launch. A pid
that no longer exists is `stopped`.

## Stop, launch and health

- Stop writes the existing `quit` request to `control.json`, the same request
  as `recall quit` and the menu. A recorder that does not exit in time leaves
  a stop intent and later passes report `attention` without asking again.
- Launch opens `<data>/Current.app` through LaunchServices with `open -n -g
  --env RECALL_UPDATE_LAUNCH_ID=<id>`. It throws `notStarted` only when the
  bundle identity changed before spawning or the spawn itself failed. A
  non-zero exit from `open` is an uncertain launch and is not retried.
- Health takes the first capture from the new launch's status, then requires
  a timeline entry since that capture and an MCP `tools/list` reply from the
  same data.

Pause, call mode, screen capture off and a not-ready app come from
`control.json` and `app-status.json`. A call or pause holds the switch before
the stop. A recorder that is not ready cannot be approved.

The enrolled app's own receipt in `StagedUpdatePreview` stops writing
`update-status.json` once `update-runner.json` exists, so the two writers do
not overwrite each other.

## Checked without a device

`swift test --filter UpdateRunnerTests` compiles a small arm64 recorder with
`clang`, places it in two disposable enrolled bundles with simulated
signatures and a throwaway review key, and spawns it directly. It honours the
real `control.json` quit request and writes the real `app-status.json`
fields. The suite covers the locked prerequisites, a switch after the exact
approval, one `run` holding its offer while a separate approval arrives, a
call hold, a busy recorder, a status file that names another process, a stop
that never finishes, a candidate that never captures and rolls back, a
candidate that dies at launch or reports another launch ID, and a tampered
candidate. Nothing records, signs, installs or touches a real
recorder.

## Still not proven

- LaunchServices launch with `--env` and the Search and MCP probes against a
  real database have not run. They need an attended, signed install.
- `updateReady` is as fresh as the last status write, which can be up to the
  status heartbeat old.
- The schema the host reports is the reviewed build's schema, not one read
  from the database. Only same-schema pairs are accepted.
- Capture times in the status file have whole-second precision.
