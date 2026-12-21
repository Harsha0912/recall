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

## When the library failed to open

Every one-click request needs the library check, including one for an update that was already downloaded. When Recall couldn't open its library, Update Now is not offered for a downloaded update, and a request from the menu or the command is refused. Nothing installs on its own in that state. The menu says to quit Recall and open it again, and that the downloaded update may install when Recall quits. Sparkle's documentation says such an update may still be installed after the app terminates, so the wording says "may". With nothing downloaded, the same refusal says to quit and reopen. The standard updater window keeps its existing behavior.

## After the restart begins

If Recall is still running a minute after the restart began, the menu says so. When Sparkle offers to ask Recall to quit again, choosing Update Now retries after a new notice. Otherwise the line says the update may install when Recall quits.

## Cancel

**Cancel Update**, or `recall update-now --cancel`, works until the 10-second notice ends:

- While checking or downloading, Recall stops Sparkle's session.
- While Sparkle is extracting the download, which it cannot interrupt, Recall remembers the cancel and declines the update when Sparkle says it is ready. The version is not marked as skipped.
- When Sparkle installs an update that was already downloaded, it skips the ready step. A cancel then holds the restart that Sparkle asks for next.
- After the update is staged, Recall holds the restart. The menu says the downloaded update may install when Recall quits, and Update Now installs it after a new notice.

Once the notice ends and Recall hands the restart to Sparkle, cancel is refused. The menu drops Cancel Update and says it is too late to cancel. The command gets the same line and fails, and its report marks the update as not cancelable.

A cancel holds restarts only while something is staged or the canceled Sparkle session is still open. Neither Check for Updates… nor a late reply from Sparkle can release that hold. Once the canceled session closes with nothing staged, the hold ends, so a later update chosen in Sparkle's own window installs as before. An error after the update is staged ends the session with that error and drops the held restart.

## How the command reaches the app

The command never opens the library, reads the Keychain or starts a second database connection. It only exchanges small requests and answers with the running app.

The command writes an `updateNow` field to `control.json`. Older builds ignore that field. It does not reuse the `request` kind: an older app reads an unknown request kind as an unreadable control file, and an unreadable control file means paused. Each request names the running copy's launch ID, lasts 15 seconds, and is ignored if it was already present when the app started. The command only writes one when the running app is this same copy, build and version, and `control.json` already exists. If no answer comes within 20 seconds, the command withdraws its request, so a late answer can never act on it.

1. **Check.** The command asks the app for a readiness proof. The app answers with whether this copy passes the signature checks, the schema version of its open library, and whether that library holds any history recorded before the moment of the request. The answer is tied to that request and stays in the status for one minute. It contains no counts, times, names or content.
2. **Install.** Only when the proof is complete does the command ask for the install. A failed, partial or missing proof means no install request is written.
3. **Follow.** The app reports progress in the `appUpdate` field of `app-status.json`. Each update has a session ID, and the app keeps the last eight request times it answered, so two commands in the same moment each see their own answer. A second request joins the running session. A cancel ends it for everyone waiting. A new session that starts after it is reported as a different request. If another command's request replaced this one before the app saw it, the command says an update started elsewhere.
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

Anything else is reported as not verified, with the next step. If the command's wait runs out, it says that Recall keeps going, will show its 10-second notice, and can be stopped with `recall update-now --cancel`.

## What stays the same

- The update choice in Settings is never written by Update Now. Automatic installs, daily checks and gentle reminders behave as before.
- The menu shows Update Now in place of Restart to Update and Recall X Is Available…. Check for Updates… stays in the menu and Settings and still opens Sparkle's window with release notes.
- Recall never quits or signals other apps.

## Kept across the restart

Sparkle replaces the bundle in place, and the release tools keep the team, designated requirement and schema 10. In the data folder, Update Now writes only its request field in `control.json` and its report in `app-status.json`. It does not change:

- The database.
- The server address or token file.
- Image grants and revocations.
- The selected pause.
- Keychain items.

Tests check that grants, revocations and their identity scoping are unchanged by the files the update writes. Whether an app may use a grant after the restart is still decided by the existing identity checks, and a different launcher identity never inherits a grant. Open AI connections need to reconnect to use the new version. Search page sessions start again.

## The first signed install

There is no path inside the app from the RC4 preview or any other copy without the signed feed. Settings and the command give one next step: when a signed release is published, follow the upgrade steps in its release notes. Those steps identify which copy to replace.

Because the signer differs, macOS may ask for permissions again and Keychain access may need approval. The release notes say what to expect. Signed copies update in one click after that.

## Limits

- No Developer ID release exists yet, so no real update has run through this path. Sparkle's callbacks are exercised through a router with fakes, and the command through the real updater and a generated library.
- The free-space estimate is coarse. Sparkle still reports any real failure, and Recall shows it.
- Lines about a finished update stay for 10 minutes.

See `AppUpdater.updateNow`, `UpdateNowRouter`, `UpdateNowDesk`, `UpdateNowClient`, `SignedUpdateIdentity` and `Tests/RecallAppTests/UpdateNowEndToEndTests.swift`.
