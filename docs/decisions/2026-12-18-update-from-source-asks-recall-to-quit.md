# Update from source by asking only this copy of Recall to quit, never by force

People who build from source update with `git pull --ff-only` and then `scripts/install.sh --update`, adding the same `--prefix` and `--bin-dir` they installed with. The installer itself never pulls or fetches. As before, `scripts/build-app.sh` may need Swift packages that are not yet cached.

`--update` only updates an existing install. Before it builds, it stops if `<prefix>/Recall.app` is missing or is not a Recall build, or if the `recall` command is a file or a link to another copy. Those cases usually mean a different prefix or someone else's `recall`, so the message names `--prefix`, `--bin-dir` and the plain first-install command.

It builds the new app and runs every existing check before anything is stopped. These checks are the bundle shape, the verification-only refusal, strict signature verification for certificate builds, the signature-downgrade refusal and the schema check for signed installs. A failed check leaves the running app alone.

## Which app is asked to quit

The installer asks only the Recall running from `<prefix>/Recall.app`, as the current user, to quit. It finds that process by its exact executable path, limited to the current user. For each pid it asks AppKit for that running application and sends the standard quit request only if the bundle identifier is Recall's and the executable resolves to this copy. That is the same graceful request as Quit Recall in the menu, so Recall saves before it exits. It sends no signal and never force-quits.

It does not use plain `recall quit`. That command addresses whichever app serves the current data folder, which can be a copy in another folder. When this copy's own command can address only that pid's launch, the installer asks through it first. See `2026-12-18-update-asks-the-running-copy-through-its-own-command.md`. A copy running from another folder, another user's copy and any other program are never asked to quit. If another user runs Recall from the same folder, nothing changes and the message says so. If the bundle check fails, nothing changes.

If Recall is still running 60 seconds after the request, nothing changes and no second copy is opened. The message says Recall may still be saving and may quit by itself once it finishes, in which case the user opens it again.

## Assistant connections

When both the installed and the new build carry the same schema stamp, the update leaves assistant connections alone. They keep running, and each may keep using the previous version until its app reconnects. The installer says so after it installs.

When the schema differs or either stamp is missing, the installer keeps the earlier protection. It checks for helpers using this copy before it asks a running app to quit, then checks again before replacement. Each wait lasts up to 15 seconds. A busy helper found on the first check leaves the recorder running. If one remains, nothing is replaced, the old copy is opened again if it was running, and the message gives the pid and asks the user to wait for a command to finish or close its Recall connection. After quitting manually, the user opens Recall again. No older program may hold the database while a new one could change its layout. An `lsof` result with warnings counts as still running.

If no matching app is running but `RecallApp` from this copy is still open, nothing changes. This covers an app the path match missed.

## Unchanged

The swap and rollback are the same as a plain install. The installer opens the copy at `<prefix>/Recall.app` again only if it was running before.

`--force` keeps its meaning, which is to replace a running copy and a `recall` file that is not our link. It asks only this copy to quit, the same way, and no longer sends SIGTERM after 15 seconds. If Recall does not quit, nothing is replaced. `--force` does not wait for assistant connections, as before. `--update` cannot be combined with `--force` or the attended modes, which are unchanged. `--allow-signature-downgrade` still has to be given on its own.

## Limits

- A host can start a new connection from an older build between the last check and the swap.
- The installer cannot see open files of other users.
- Connections started from a copy that an earlier install already replaced hold a different file and are not seen.
- Ad hoc to ad hoc updates are not refused on a schema change, as before. They wait for connections instead.
- If `lsof` warns on every run, for example because of an unreachable network volume, every update stops until the warning is gone.
- The new copy is opened with `open -n`, as before.

See `scripts/install.sh` and `updateAsksOnlyItsOwnRecallToQuitAndReopensOnlyTheCopyItReplaced` in `Tests/RecallCLITests/InstallScriptTests.swift`.
