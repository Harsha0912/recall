# Update asks the running copy to quit through its own command first

`scripts/install.sh --update` and `--force` ask a running Recall to save and quit before they replace it. They used only AppKit's standard quit request. In a sandboxed check the request was reported as sent, but the app never received it, so the installer waited 60 seconds and changed nothing. Recall already reads its own requests from `control.json`, so the installer now uses that route first and keeps the AppKit request as the fallback.

## What the installer does

For each pid the existing checks find, the installer:

1. Uses the same AppKit check as before, without sending anything, to confirm the pid is Recall's bundle ID running `RecallApp` from this copy.
2. Runs `recall quit --app-only --app-pid <pid>` from that same copy. It runs the command only when `Contents/MacOS/recall` is a regular file, not a link, the copy passes `codesign --verify --deep --strict`, and the pids from this copy are the only `RecallApp` processes the user runs. A Recall from another folder could share the data folder, and an older build would not check the launch ID. It never runs a command from `PATH`, the build folder or another copy.
3. Sends the AppKit quit request exactly as before if the check fails, the command is not eligible, or the command does not confirm that it asked. A command from before this change rejects the unknown option without doing anything, so older installs fall back to the AppKit request.

It does not send both requests to the same pid. After either one, the 60-second wait, the messages and the rollback are unchanged. Nothing is force-quit and no helper is stopped.

## What `--app-pid` checks

The option is hidden. The command asks only when all of these hold:

- `app-status.json` in the data folder is fresh and its pid is still running.
- That pid is the one given.
- The status names this copy's `Recall.app`, compared after resolving links.
- The status carries the same version and build revision as this command, so the app that reads the request knows how to check it.
- The status carries a launch ID.
- `control.json` already exists. The command never creates it.

It then writes the same quit request as `recall quit`, plus that launch ID. It does not wait, and it leaves assistant connections open, like Quit Recall in the menu. Other settings in `control.json` are kept.

## What the app checks

A request that carries a launch ID is acted on only by the app with that launch ID. Another Recall that shares the data folder, a copy opened later, or a copy from another folder ignores it. A request without a launch ID, as `recall quit` and `recall server` write it, behaves as before. The one-minute lifetime and the rule that a request present at launch is ignored are unchanged.

## Limits

- When upgrading from an older copy for the first time, the installer still uses the AppKit request. Only an installed copy with this change and a matching build stamp can accept the new request. A build from a source ZIP has no stamp.
- Any other `RecallApp` the user runs, such as a test copy, turns the new route off for that update.
- Run by hand, `--app-pid` does not look for other running copies. The installer does.
- If the command asks and the app does not quit within 60 seconds, nothing is replaced and the AppKit request is not sent as well. A missed request costs a rerun. A second request could reach an app that is already saving.
- The command uses the data folder from the installer's environment. If the running app uses another folder, the status does not match and the AppKit request is used.
- Another `recall` command that writes a request in the same moment can replace the quit request. The installer then stops after 60 seconds as before.
- Ad hoc signature checks confirm that the copy is intact, not who built it.
- Unit tests and the install script tests use fake tools. The real proof is a run of the installer against a running test copy, through the sandboxed AppKit stand-in and a normal session.

See `AppRequests.askToQuit` in `Sources/RecallCLI/AppRequests.swift`, `AppRequestInbox` in `Sources/RecallCore/AppRequest.swift` and `ask_to_quit` in `scripts/install.sh`.
