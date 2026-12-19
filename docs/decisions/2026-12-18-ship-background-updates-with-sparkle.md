# Ship background updates with Sparkle 2 behind user consent and safety waits

Regular Recall users need updates that arrive without a manual reinstall and never surprise them. Recall now uses Sparkle 2.10.1 for that. The existing attended update channel, the trial session and the update probe stay as they are and keep their own builds.

## What we chose

- Sparkle 2.10.1, pinned with `exact:` in `Package.swift` and linked only into `RecallApp`. It supports signed feeds (`SURequireSignedFeed`, since 2.9) and checks the archive signature before it unpacks anything (`SUVerifyUpdateBeforeExtraction`, since 2.7.3). Sparkle 2.11 adds `SURequireFeedBundleIdentifier`. We can move to it once it has had some use. Recall's code does not depend on it.
- `UpdateAvailability` turns the updater off unless the build has an HTTPS feed, a 32-byte EdDSA public key and both signing switches on. It also turns it off for verification builds, builds on the attended channel, binaries outside an `.app`, and translocated apps. A build that sets automatic checks, automatic installs or JavaScript in its Info.plist is refused, so a build can never opt users in by itself. The settings screen shows why updates are off instead of a switch that does nothing.
- Consent lives where Sparkle keeps it, in the app's own defaults (`SUEnableAutomaticChecks`, `SUAutomaticallyUpdate`). An update keeps it because the bundle identifier stays the same. `UpdateConsent` reads it as undecided, off, ask before installing, or install automatically. Recall writes these values only through `AppUpdater.setConsent`, which only a user action calls.
- Updates are opt-in and off by default. The shipping Info.plist sets `SUEnableAutomaticChecks` to false, and the permission delegate also returns false, so Sparkle never shows its own prompt. Recall shows no popup either. Settings › General invites the choice, and the Recall menu shows Choose How Recall Updates… until one is made. Until then Recall starts no updater and writes no update preference. Check for Updates still works when the user picks it. After a choice, the updater starts once onboarding has saved its record and the Mac is unlocked.
- Sparkle hands Recall the downloaded and verified update through `willInstallUpdateOnQuit`. `AppUpdater` installs it on the housekeeping tick only when no `UpdateHold` is taken, the database is open and idle, no backup cleanup is pending, call mode is off and the Mac is unlocked. The user must also have left the keyboard and mouse alone for 90 seconds, with no Recall window open. A locked screen, screen saver, sleeping display, sleep or a switched-out session still blocks it. Restart to Update skips the idle wait but still waits for all the other conditions. Sparkle's relaunch request goes through the same check (`shouldPostponeRelaunchForUpdate`). If no safe moment comes, Recall does not interrupt. The menu keeps Restart to Update with the reason it waits, and Sparkle installs on the next quit, logout or restart.
- Only Install Updates Automatically restarts Recall by itself. If the user switches to another choice while an update waits, Recall stops the automatic restart and waits for Restart to Update or a quit.
- If Recall could not open its library, it never restarts by itself, because the user may need to see the error. Restart to Update then installs right away, since a newer build may be the fix. While Recall is still opening or upgrading its library, both paths wait.
- When the user clicks Install and Relaunch in Sparkle's window at an unsafe moment, Recall keeps the version and shows Restart to Update with the reason in Settings and the menu.
- Recall never quits, signals or restarts other apps. Open text connections can keep using the previous version. Pair again to share screen images. Local and paired requests count as busy while they are running.
- Scheduled reminders use Sparkle's gentle reminder hooks. With Check Daily and Ask Before Installing, a new version appears as a Recall X Is Available… item in the Recall menu instead of a window over the user's work. Choosing it opens Sparkle's standard alert.

## Costs

- Sparkle adds a signed framework, its `Autoupdate` tool and `Updater.app` to the bundle. The build script must sign them inside out with the app's identity. The release needs an EdDSA key in the release Keychain, and losing it means shipping a key rotation.
- A user who never pauses for 90 seconds while unlocked gets the update at their next quit or restart. That is slower, but it never interrupts them.
- A user who never opens Settings or the menu item stays on the installed version. That is the cost of opt-in.
- 90 seconds without input can still fall inside a long read or a video. Any open Recall window, call mode or a hold still blocks the restart.

## Files

`Sources/RecallApp/AppUpdater.swift`, `SparkleUpdateEngine.swift`, `UpdateAvailability.swift`, `UpdateConsent.swift`, `UpdateHolds.swift`, `AppDelegate+Updates.swift`, and `Tests/RecallAppTests/AppUpdaterTests.swift`.

## When an update waits

An update waits for deletion, pending purge, page cleanup and active local-server and paired-session requests. The app checks client inactivity twice, at least 350 ms apart. An idle connection alone does not block it. A text reply leaves the busy count just before its transport writes it. The quiet interval gives the write time to finish but does not guarantee delivery. A new request can also arrive after the last check.

An ordinary restart leaves standalone text helpers alone. A paired visual session ends with the running app. The client may need to reconnect and pair again. Routine background releases must keep the data schema compatible with open helpers. A migration needs a separate attended procedure.
