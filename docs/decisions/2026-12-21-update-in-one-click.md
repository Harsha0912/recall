# Update in one click from the menu or the recall command

Installing a signed update took three windows: Check for Updates…, Install Update, then Install and Relaunch. People asked for one action they could choose, or ask an agent to run for them. Recall now has **Update Now** in the menu and in Settings › General, and the `recall update-now` command asks the running copy to do the same thing.

## Which installs qualify

Update Now installs only when all of these hold:

- The build has the signed Sparkle feed and switches that `UpdateAvailability` already requires. That is only a configuration check.
- The running bundle passes the update identity check in `UpdateIdentity.inspect`. It needs a release stamp rather than a verification stamp, and the app, command, SQLCipher and embedded Sparkle parts must be signed by one team.
- The app signature satisfies the Developer ID Application requirement.

Builds without the feed never show the action. On builds with the feed, Recall runs the signature checks each time Update Now is chosen, before it touches Sparkle. A copy that fails them shows the next step instead of the action for the rest of that launch. The RC4 preview, ad hoc and Apple Development builds, source builds, verification builds and attended-channel builds do not qualify. Settings, the menu and the command show one next step instead.

## What one action does

1. Checks the signature as above.
2. Checks the signed feed through Sparkle without opening Sparkle's windows. Sparkle still verifies the feed and archive signatures exactly as before.
3. Leaves an informational-only update or a major upgrade for review in Sparkle's own window, and installs neither.
4. Stops before downloading when free space on the app's volume is below three times the archive size plus 256 MB.
5. Downloads and waits for every existing hold: saving, cleanup, active AI app requests, call mode, a locked or sleeping Mac, backup cleanup and a library that is still opening.
6. Shows **Restarting** beside the menu bar icon and a line in the menu and Settings for 10 seconds, then restarts Recall. If a hold appears during the notice, the wait starts again. A full 10-second notice follows once the hold ends.

A download that Sparkle already finished, or an Install and Relaunch that was postponed, goes straight to the wait and the notice.

A request from `recall update-now` also waits for a 90-second break from the keyboard and mouse with no Recall window open, so it never restarts Recall while someone is using the Mac. Choosing Update Now in the menu skips that wait. The command is for an agent to run only when the person asks. Recall does not offer it as an MCP tool.

**Cancel Update**, or `recall update-now --cancel`, works until the restart. After a cancel, a downloaded update waits until the next quit or until the person chooses to update again. Late replies from Sparkle after a cancel never restart Recall.

## How the command reaches the app

The command writes an `updateNow` field to `control.json`. Older builds ignore that field. It does not reuse the `request` kind: an older app reads an unknown request kind as an unreadable control file, and an unreadable control file means paused.

The request names the running copy's launch ID, lasts 15 seconds, and is ignored if it was already present when the app started. The command only writes it when the running app is this same copy, build and version, and `control.json` already exists. If no answer comes within 20 seconds, the command withdraws the request and says nothing was requested, so a late answer can never start an update.

The app reports progress in the `appUpdate` field of `app-status.json`. Each update has a session ID in that report, and each command follows its own session:

- A second request joins the running session.
- A cancel ends it for everyone waiting.
- A new session that starts after it is reported as a different request, never as this one's result.

The command reports success only when all of these hold after the restart:

- The same copy starts again, with a new launch.
- It runs the version it was installing, or a newer version when no target was named.
- Its library opened on the same schema.
- A pause the person had, including one chosen during the wait, is still on.
- The command can read the history through the same path as `recall search`.

Anything else is reported as not verified, with the next step. If the command's wait runs out, it says that Recall keeps going, will show its 10-second notice, and can be stopped with `recall update-now --cancel`.

## What stays the same

- The update choice in Settings is never written by Update Now. Automatic installs, daily checks and gentle reminders behave as before.
- The menu shows Update Now in place of Restart to Update and Recall X Is Available…. Check for Updates… stays in the menu and Settings and still opens Sparkle's window with release notes.
- Recall never quits or signals other apps.

## Kept across the restart

Sparkle replaces the bundle in place, and the release tools keep the team, designated requirement and schema 10. The following stay as they were:

- The data folder and database.
- The server address and token file.
- Image grants and revocations, which stay scoped to the launcher that was granted.
- The selected pause.
- Keychain items.

Open text connections keep the previous version until their app reconnects. Screen image connections reconnect with their existing approvals. Search page sessions start again. A different launcher identity never inherits a grant.

## The first signed install

There is no path inside the app from the RC4 preview or any other copy without the signed feed. Settings and the command give one next step: when a signed release is published, follow the upgrade steps in its release notes. Those steps identify which copy to replace.

Because the signer differs, macOS may ask for permissions again and Keychain access may need approval. The release notes say what to expect. Signed copies update in one click after that.

## Limits

- No Developer ID release exists yet, so no real update has run through this path. The Sparkle driver is exercised through fakes and the release tools' existing checks.
- The free-space estimate is coarse. Sparkle still reports any real failure, and Recall shows it.
- Lines about a finished update stay for 10 minutes.

See `AppUpdater.updateNow`, `UpdateNowDriver`, `SignedUpdateIdentity`, `UpdateNowCommand` and `Tests/RecallAppTests/AppUpdaterTests.swift`.
