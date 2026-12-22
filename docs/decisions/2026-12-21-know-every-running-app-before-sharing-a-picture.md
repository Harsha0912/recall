# Know every running app before sharing a picture

A picture can be shared with an AI app only when every visible app is known and no excluded app is running. Two things decide that.

**Naming the window server.** ScreenCaptureKit lists macOS's `WindowServer` without a bundle identifier, so with a video trial on, pictures were left without an app list. `WindowServerProcess` now names it `com.apple.WindowServer` when all of these hold for the running process:

- its program is at `WindowServer`'s path in the sealed system folder
- it runs as the `_windowserver` user and was started by `launchd`
- its running code is signed by Apple with that identifier

A window's title or an app's name is never used. If a check fails or can't finish, the process stays unnamed. Any other unnamed process on screen still means no app list. The name is added only while a video trial is on and it has a window on screen, and not when an exclusion would match it, so the capture filter stays the same.

**Proof for the whole time.** A picture is shared only when there is proof for all of its time, from a few seconds before it until it is released. Time without proof counts as unknown, and unknown means not shared. `AppPresence` keeps the last minute of answers about which apps are running and which windows are open.

Proof about running apps is all of these:

- a full reading of the running apps from a few seconds before the picture, another asked for after it, and no long gap between readings
- each reading came back promptly
- in between, Recall was never too busy to keep track. A busy stretch counts as unknown
- Recall was already watching for app changes, and the Mac didn't sleep, wake or switch users
- no reading and no notice showed an excluded app, or a helper of one. A helper counts as the app it is inside, even without its own identifier. If the app it is inside can't be read, that counts as unknown.

Proof about open windows follows the same timing. In all of those checks:

- the list of windows could be read
- no excluded, private or unread browser window was open, on screen or not, and none on a page Recall always leaves out, such as browser settings. This holds even when private windows are recorded. Tiny helper windows that browsers keep open all the time are the only exception.
- no other window seen as private was still open
- no Recall window was open, except in a picture marked as showing the window that [recording Recall's own windows](record-recalls-own-windows.md) has checked and approved
- no window of Notification Center or another system panel was on screen, which includes desktop widgets

An answer describes some moment between when it was asked for and when it came back. So it covers the time after a picture only if it was asked for after that picture, and the time before only if it had come back by then. A notice that one app started or quit can add to the answers, but never replaces a full reading. All times come from a clock that setting the date doesn't change.

The app list also names every other running app macOS reports, with or without a window or an interface, so hiding or excluding one later applies to earlier pictures too. Recall itself is not added to the list. Nor is an app without an identifier that has no window on screen, since no hide or exclude rule can name one.

The cost is that AI apps get no pictures while an excluded app is running or Notification Center shows something, or for a few seconds around the start of a recording, a sleep, a user switch or a busy moment in Recall. The hide and exclude rules, the tables and the stored formats don't change. What gets recorded from other apps doesn't change either. With [Record Recall's Own Windows](record-recalls-own-windows.md) on, more of Recall's windows may be recorded, because a window showing a picture without an app list is left out, and more pictures now have one. Pictures saved without an app list stay that way.

Recall counts how many pictures passed this check and how many were refused. Its diagnostics also show the reasons. It never logs an app, a window or a picture.
