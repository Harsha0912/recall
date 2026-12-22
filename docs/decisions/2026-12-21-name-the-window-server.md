# Name macOS's own window server from its running process

A picture can be shared with an AI app only when Recall can name every app in it. ScreenCaptureKit lists macOS's `WindowServer`, which owns the menu bar's background, without a bundle identifier. With a video trial on, that left every picture without its app list.

`WindowServerProcess` now names it `com.apple.WindowServer`. All of these must hold for the running process:

- its program is at `WindowServer`'s path in the sealed system folder
- it runs as the `_windowserver` user and was started by `launchd`
- its running code is signed by Apple with that identifier

A window's title or an app's name is never used. If any check fails or can't finish, the process stays unnamed and the picture isn't shared. So does any other unnamed process on screen.

The name is added only while a video trial is on, and not when an exclusion would match it, so the capture filter stays the same.
