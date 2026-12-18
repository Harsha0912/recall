# Update from source by asking Recall to quit, never by force

People who build from source update with `git pull --ff-only` and then `scripts/install.sh --update`, adding the same `--prefix` and `--bin-dir` they installed with. The installer itself never pulls or fetches. As before, `scripts/build-app.sh` may need Swift packages that are not yet cached.

`--update` only updates an existing install. Before it builds, it stops if `<prefix>/Recall.app` is missing or is not a Recall build, or if the `recall` command is a file or a link to another copy. Those cases usually mean a different prefix or someone else's `recall`, so the message names `--prefix`, `--bin-dir` and the plain first-install command.

It builds the new app and runs every existing check before anything is stopped. These checks are the bundle shape, the verification-only refusal, strict signature verification for certificate builds, the signature-downgrade refusal and the schema check for signed installs. A failed check leaves the running app alone.

If the installed copy is running, or its `RecallApp` or `recall` file is still open, the installer runs that copy's own `recall quit --wait 30`. Recall saves and exits by itself, as it does with Quit Recall in the menu. The installer finds the app only by its exact executable path and open files only by file path. It sends no signal, uses no AppleScript and never looks up processes by name, so an unrelated `recall` program is never touched.

If Recall is still running 10 seconds after the request, nothing changes and no second copy is opened. This happens when Recall refuses or is still saving, when it uses a different `RECALL_DATA_DIR`, or when the build predates `recall quit`. The message says to quit from the menu bar icon, wait for saving, or run with the same `RECALL_DATA_DIR`, and then run the same command again.

Then the installer waits up to 15 seconds for every process with this copy's files open. Builds with cooperative quit close their assistant connections within 10 seconds and refuse to reconnect while the quit is held. Connections from older builds keep running until their host ends them. If one remains, nothing is replaced, the old copy is opened again if it was running, and the message gives the pid and asks the user to quit that assistant app or turn off its Recall connection. This keeps the documented rule that no older program may hold the database while a new one could change its layout. An `lsof` result with warnings counts as still running.

The swap and rollback are the same as a plain install. The installer opens the copy at `<prefix>/Recall.app` again only if it was running before. A copy running from another folder is neither quit nor opened.

`--force` keeps its meaning, which is to replace a running copy and a `recall` file that is not our link. It now asks Recall to quit the same way and no longer sends SIGTERM after 15 seconds. If Recall does not quit, nothing is replaced. `--update` cannot be combined with `--force` or the attended modes, which are unchanged. `--allow-signature-downgrade` still has to be given on its own.

Limits: a host can start a new connection from an older build between the last check and the swap. The installer cannot see processes of other users. The new copy is opened with `open -n`, as before.

See `scripts/install.sh` and `updateAsksRecallToQuitAndReopensOnlyTheCopyItReplaced` in `Tests/RecallAppTests/InstallScriptTests.swift`.
