# Know every running app before sharing a picture

A picture can be shared with an AI app only when every visible app is known and no excluded app is running. Two things decide that.

**Naming the window server.** ScreenCaptureKit lists macOS's `WindowServer` without a bundle identifier, so with a video trial on, no picture had an app list. `WindowServerProcess` now names it `com.apple.WindowServer` when all of these hold for the running process:

- its program is at `WindowServer`'s path in the sealed system folder
- it runs as the `_windowserver` user and was started by `launchd`
- its running code is signed by Apple with that identifier

A window's title or an app's name is never used. If a check fails or can't finish, the process stays unnamed. Any other unnamed process on screen still means no app list. The name is added only while a video trial is on and it has a window on screen, and not when an exclusion would match it, so the capture filter stays the same.

**Checking the running apps.** `AppPresence` keeps the last minute of answers about which apps are running and which windows are open. A picture keeps its app list only when the answers cover the time from 5 seconds before it until it is released, with no gap over 6 seconds, and in all of them:

- the lists of apps and windows could be read
- no excluded app or helper was running
- no excluded, private or unread browser window was open, on screen or not, and none on a page Recall always leaves out, such as browser settings. This holds even when private windows are recorded. An unread helper window under 50 points wide or tall is ignored, since browsers keep some open all the time.
- no other window seen as private was still open
- no Recall window was open

A notice that one app started or quit can add to the answers, but never replaces a full reading.

The app list also names every other running app macOS reports, with or without a window or an interface, so hiding or excluding one later applies to earlier pictures too. Recall itself is not added to the list. Nor is an app without an identifier that has no window on screen, since no hide or exclude rule can name one.

The cost is that AI apps get no pictures while an excluded app is running, or for the first few seconds of a recording. What gets recorded, the hide and exclude rules, the tables and the stored formats don't change. Pictures saved without an app list stay that way.
