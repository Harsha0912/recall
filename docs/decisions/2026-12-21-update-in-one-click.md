# Update in one click from the menu or the recall command

Installing a signed update took three windows: Check for Updates…, Install Update, then Install and Relaunch. People asked for one action they could choose, or ask an agent to run for them. Recall now has **Update Now** in the menu and in Settings › General, and the `recall update-now` command asks the running copy to do the same thing.

## Which installs qualify

Update Now installs only when all of these hold at the moment it is chosen:

- The build has the signed Sparkle feed and switches that `UpdateAvailability` already requires. That is only a configuration check.
- The running bundle passes the update identity check in `UpdateIdentity.inspect`. It needs a release stamp rather than a verification stamp, and the app, command, SQLCipher and embedded Sparkle parts must be signed by one team.
- The app signature satisfies the Developer ID Application requirement.
- The library Recall already has open answers a readiness check: its schema version reads back, and a query for history recorded before a given moment returns an answer. An empty library qualifies. A library that is still opening, failed to open, or cannot answer does not.

Builds without the feed never show the action. On builds with the feed, Recall runs the signature and library checks each time Update Now is chosen, before it touches Sparkle. A copy that fails the signature checks shows the next step instead of the action for the rest of that launch. The RC4 preview, ad hoc and Apple Development builds, source builds, verification builds and attended-channel builds do not qualify. Settings, the menu and the command show one next step instead.

## What one action does

1. Runs the checks above.
2. Checks the signed feed through Sparkle without opening Sparkle's windows. Sparkle still verifies the feed and archive signatures exactly as before.
3. Leaves an informational-only update or a major upgrade for review in Sparkle's own window, and installs neither.
4. Stops before downloading when free space on the app's volume is below three times the archive size plus 256 MB, or when the free space cannot be read.
5. Downloads and waits for every existing hold: saving, cleanup, active AI app requests, call mode, a locked or sleeping Mac, backup cleanup and a library that is still opening.
6. Shows **Restarting** beside the menu bar icon and a line in the menu and Settings for 10 seconds, then restarts Recall. If a hold appears during the notice, the wait starts again. A full 10-second notice follows once the hold ends.

A download that Sparkle already finished, or an Install and Relaunch that was postponed, goes straight to the wait and the notice. Once the notice has run and the install starts, a second postpone request from Sparkle is declined so the restart goes ahead.

A request from `recall update-now` also waits for a 90-second break from the keyboard and mouse with no Recall window open, so it never restarts Recall while someone is using the Mac. Choosing Update Now in the menu skips that wait. The command is for an agent to run only when the person asks. Recall does not offer it as an MCP tool.

## When the library is unavailable

Every one-click request needs the library check, including one for an update that was already downloaded. When Recall couldn't open its library, or lost it after opening, Update Now fails closed:

- Update Now is not offered, whatever the update choice or the current wait, including a wait for a call or for the person's choice.
- A request from the menu or the command is refused.
- A one-click update that is already waiting stops as soon as the library becomes unavailable, before its notice, and its restart is held.

The menu and the command say to follow Recall's steps for the library first, and that a downloaded update may install when Recall quits. They never suggest quitting and reopening, because Recall's own recovery steps warn that trying again can create an empty library when the original is missing. Sparkle's documentation says such an update may still be installed after the app terminates, so the wording says "may". The standard updater window keeps its existing behavior.

## After the restart begins

If Recall is still running a minute after the restart began, the menu says so. When Sparkle offers to ask Recall to quit again, choosing Update Now retries after a new notice. Otherwise the line says the update may install when Recall quits.

## Cancel

**Cancel Update**, or `recall update-now --cancel`, works until the 10-second notice ends:

- While checking or downloading, Recall stops Sparkle's session.
- While Sparkle is extracting the download, which it cannot interrupt, Recall remembers the cancel and declines the update when Sparkle says it is ready. The version is not marked as skipped. This includes an update Sparkle had already downloaded, which it extracts again before the ready step.
- When Sparkle resumes an install it had already begun, it skips the ready step. A cancel then holds the restart that Sparkle asks for next. If the cancel lands before Sparkle asks, the command only reports that the update was canceled. The menu adds that the downloaded update may install when Recall quits once Sparkle asks.
- After the update is staged, Recall holds the restart. The menu says the downloaded update may install when Recall quits, and Update Now installs it after a new notice.

`recall update-now --cancel` names the last update session it saw in the status. The app cancels only that session. If a different update is running by the time the request arrives, for example one chosen in the menu after the command looked, the app leaves it running and the command fails and says to run `--cancel` again. The same applies after the restart was handed off: only a command that saw that update is told it is too late.

`recall update-now --cancel` succeeds with "No update was in progress." only when nothing is running and nothing is downloaded. When a downloaded update is held, it fails and says that update may install when Recall quits. Check for Updates… while a canceled update is held shows that line again, then opens Sparkle's window.

Once the notice ends and Recall hands the restart to Sparkle, cancel is refused. The menu drops Cancel Update and says it is too late to cancel. The command gets the same line and fails, and its report marks the update as not cancelable.

A cancel holds restarts only while something is staged or the canceled Sparkle session is still open. Neither Check for Updates…, a late reply from Sparkle, nor another Update Now that Sparkle turns away while the canceled session is still open can release that hold. Once the canceled session closes with nothing staged, the hold ends, so a later update chosen in Sparkle's own window installs as before. An error after the update is staged ends the session with that error and drops the held restart.

## How the command reaches the app

The command works out which copy it belongs to from the file that is actually running, not from how it was launched. The kernel reports the path, device and inode of the running executable, so the `recall` link in a `bin` folder, a relative link and a launch by name from `PATH` all lead to the same file. That file must be `Contents/MacOS/recall` inside an `.app` folder. None of those folders may be a link, the path must still name the running file, and the file must have exactly one name. The build stamp comes from that bundle's own `Info.plist`. A copy outside a bundle, a hard link, a command pointed at another copy, or a bundle without a release stamp gets the same "different copy" answer as before. The app's own checks of path, launch, version, build and signature are unchanged. See `RunningCommandCopy`.

The command never opens the library, reads the Keychain or starts a second database connection. It never writes `control.json`, so it cannot race the recording switches that live there. It only exchanges small request files and answers with the running app.

Requests go in their own folder, `update-requests` in the data folder:

- The folder must be a real folder owned by the user with no access for anyone else. Otherwise neither side uses it, and the command says it couldn't send the request.
- Each request is one file named by its own ID. The command writes it under a temporary name, flushes it and renames it into place, so the app never reads half a request.
- Each request names the running copy's launch ID and lasts 15 seconds. The app takes it by renaming it, reads it without following links, and checks its size, owner, ID and launch.
- The app judges whether a request is still fresh at the moment it takes that file, and again just before it acts on it. A request that is too old at either point is answered as refused and never acted on. A request for another launch is dropped.
- At startup and while taking requests, the app removes only files with the names it creates, and leftover parts only once they are stale. Any other file or link in that folder is left alone.
- Only a copy that can install watches the folder, once a second on the main run loop. Other copies don't watch or clean it. Their status already says why they can't update, and the command repeats that line at once without writing anything.
- An app from before this change has no request marker in its status. The command says so and writes nothing.

If no answer comes within 20 seconds, the command withdraws its request. Taking and withdrawing are serialized by an advisory lock on a `lock` file in the same folder, which is never removed:

- The app only tries the lock. If the lock is busy, it takes nothing on that pass and tries again a second later, so the app never waits on it.
- The command waits up to 2 seconds for the lock, then removes its request while holding it. If the removal succeeds, the app never took the request and never will, and the command says nothing was requested.
- If the request is already gone, the app took it. The command waits up to 10 more seconds for the answer.
- If the command can't get the lock, or the removal fails for another reason, the outcome is uncertain. The command waits for an answer the same way.
- When no answer comes after the app took the request, or the outcome is uncertain, the command says Recall didn't confirm the request and may still act on it, and suggests `recall update-now --follow`. It never says nothing was requested.

The lock is needed because the file system alone did not choose exactly one winner. In testing on this macOS, removing and renaming the same file within microseconds of each other both reported success about one time in a hundred. With the lock, 2,400 deliberately overlapped rounds alongside other file activity had exactly one winner each time. The 15-second lifetime and the 20-second answer limit remain a second safeguard.

1. **Check.** The command asks the app for a readiness proof. The app answers with whether this copy passes the signature checks, the schema version of its open library, and whether that library holds any history recorded before the moment of the request. It contains no counts, times, names or content.
2. **Start or join.** If an update is running when the command begins, it joins that session and never starts another. If nothing is running, it asks for a new update, and the app starts one only if nothing is running and the last session is still the one the command saw. If another update starts in between, from another command or the menu, even one that was canceled again right away, the app refuses and the command says nothing was started. A cancel sent while nothing is running changes nothing, so it does not stop a start that follows it. Once that update is running, Cancel Update or `recall update-now --cancel` stops it like any other. A new request after a confirmed cancel starts a new update. `recall update-now --follow` only joins a running update and never starts one.
3. **Follow.** Every answer names the request ID it answers and stays in `app-status.json` for one minute. The app keeps the last eight. The command reads only the answer to its own request, so two commands in the same moment never mistake each other's answers. A cancel ends the session for everyone following it. A new session that starts after it is reported as a different update.
4. **Verify.** After the restart, the command asks the new launch for the same proof, using the moment of the first check as the cutoff for history.

The command reports success only when all of these hold:

- The same copy starts again, with a new launch.
- It runs the exact version it was installing. When the command never saw a target version, it is not verified.
- Its release build stamp differs from the old one and is not a verification build. Versions are compared by release identity, not by number, so a release of the same version core, such as a release candidate followed by its final release, qualifies when it is the target.
- The new copy passes the signature checks.
- Its library is on the same schema.
- If the library held history recorded before the first check, it still does. A new empty library that records something right after the restart does not count.
- Its recording state matches the last state the command saw before Recall quit. Paused must stay paused. Recording must stay recording. A switch to needing permission, or to paused, is reported on its own line.
- The final decision uses a fresh read of the same live launch after its proof, so a change during the proof, a quit, or a different copy is never reported as success.

Anything else is reported as not verified, with the next step. If the command's wait runs out before the notice ends, it says that Recall keeps going, will show its 10-second notice, and can be followed with `recall update-now --follow` or stopped with `recall update-now --cancel`. If the wait runs out after Recall handed the restart to Sparkle, it says Recall is restarting, that it is too late to cancel, and to run `recall status` in a minute.

## What stays the same

- The update choice in Settings is never written by Update Now. Automatic installs, daily checks and gentle reminders behave as before.
- The menu shows Update Now in place of Restart to Update and Recall X Is Available…. Check for Updates… stays in the menu and Settings and still opens Sparkle's window with release notes.
- Recall never quits or signals other apps.

## Kept across the restart

Sparkle replaces the bundle in place, and the release tools keep the team, designated requirement and schema 10. In the data folder, Update Now writes only its own request files in `update-requests` and its report in `app-status.json`. It does not change:

- The database.
- The server address or token file.
- Image grants and revocations.
- The selected pause, or anything else in `control.json`, including fields a newer build added.
- Keychain items.

Tests check that grants, revocations and their identity scoping are unchanged by the files the update writes. Whether an app may use a grant after the restart is still decided by the existing identity checks, and a different launcher identity never inherits a grant. Open AI connections need to reconnect to use the new version. Search page sessions start again.

## The first signed install

There is no path inside the app from the RC4 preview or any other copy without the signed feed. Settings and the command give one next step: when a signed release is published, follow the upgrade steps in its release notes. Those steps identify which copy to replace.

Because the signer differs, macOS may ask for permissions again and Keychain access may need approval. The release notes say what to expect. Signed copies update in one click after that.

## Limits

- No Developer ID release exists yet, so no real update has run through this path. Sparkle's callbacks are exercised through the real router with a fake Sparkle, and the command through the real updater, the real request folder and a generated library.
- The free-space estimate is coarse. Sparkle still reports any real failure, and Recall shows it.
- Lines about a finished update stay for 10 minutes.

See `AppUpdater.updateNow`, `UpdateNowRouter`, `UpdateNowDesk`, `UpdateNowBox`, `UpdateNowClient`, `SignedUpdateIdentity`, `Tests/RecallAppTests/UpdateNowEndToEndTests.swift` and `Tests/RecallAppTests/UpdateNowRoutedTests.swift`.
